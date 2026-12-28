"""dbt builds the gold, marts and serving tables from silver and tests them.

Two DAGs share the dbt project:

- transform_gold, when silver has changed: everything except the marts
  tagged "daily". That is the dimensional model, the marts people watch during
  the day, and the serving tables the merchant dashboard reads.
- transform_marts_daily, once a night: the marts tagged "daily", which are
  monthly or cohort views that a few hours of new data hardly move, and the
  tests that only warn.

transform_gold is one task that runs dbt once for all of its models. dbt builds them
in their own dependency order, a few at a time, and checks the critical ones before anything
uses them.
With a task per model, 40% of the time went into starting and stopping Airflow and
dbt, 86 times per run. The price is that Airflow shows one task: the progress of
each model is in its log. A retry repeats only the models that failed and those that
wait for them.

transform_marts_daily still has a task per model, which Cosmos makes from the dbt
project. Nobody waits for that run.

transform_gold is started by a batch load, at most every two hours, and only if
silver holds changes the last gold build has not seen or a new day has begun; see
gold_refresh.py. On a new install it starts as soon as silver is complete.
"""

from __future__ import annotations

import functools
import json
import operator
import subprocess
from datetime import datetime, timedelta
from pathlib import Path

from airflow.providers.standard.hooks.subprocess import SubprocessHook
from airflow.providers.standard.operators.empty import EmptyOperator
from airflow.sdk import DAG, BaseOperator, task
from cosmos import DbtTaskGroup, ExecutionConfig, ProfileConfig, ProjectConfig, RenderConfig
from cosmos.constants import InvocationMode, TestBehavior

from gold_refresh import record_gold_built
from platform_tasks import (
    DEFAULT_ARGS,
    GOLD_ASSET,
    MARTS_ASSET,
    SERVING_ASSET,
    SPARK_POOL,
    SPARK_POOL_SLOTS,
    load_sources,
    silver_asset,
)

DAG_DOC = """
### Gold, marts and serving (dbt)

Builds the `gold`, `marts` and `serving` tables from silver with dbt, and tests
them. The marts tagged `daily` are left to `transform_marts_daily`.

**Schedule:** runs after every second hourly batch load, if silver has changed since
the last successful run of this DAG or a new day has begun (midnight at UTC+7). The log
of the batch load's `silver` task says why it did or did not ask for a run. How often is
`GOLD_EVERY` in `airflow/dags/gold_refresh.py`. To have it sooner, trigger this DAG by hand.

| Task | What it does |
|---|---|
| `dbt_build` | Builds every model as an Iceberg table, five at a time, and checks the 36 critical ones |
| `gold_refreshed` | Notes that gold is up to date and marks the `gold`, `marts` and `serving` assets as refreshed |

**To follow a run,** open the log of `dbt_build`. It has a line when a model starts and
one when it is done, numbered `12 of 120`: 84 models and 36 checks. The slowest models are
listed at the end.

**What is checked:** that no row is repeated and no key or date is empty, in the dimensions, the
facts that carry orders and money, and the overview tables of shops and buyers
(`dbt/tests/generic/one_row_per.sql`). A model waits for the models it reads from, and
those count as done only once their check has passed. When `gold_refreshed` finishes, the three assets are marked as
refreshed. If any model fails, none of them is.

**Not checked here:** whether every user, shop, product or voucher a fact names is
in its dimension. Those checks only warn, and run once a night in `transform_marts_daily`.

**To add a model:** add the `.sql` file under `dbt/models`. The next run builds it.
Start the file with `{{ config(tags=['daily']) }}` to have it built once a night instead.

**Safe to re-run:** yes. Most models are rebuilt in full. The largest tables work out which
months can have changed since their last build and replace those; the result is the same
as a full rebuild (`dbt/macros/incremental.sql` explains how).
After a change to their SQL the next run rebuilds them in full by itself.
"""

DAILY_DAG_DOC = """
### Daily marts (dbt)

Builds the marts tagged `daily`: monthly totals, cohorts and
last-90-days views such as `commercial_executive_summary_monthly`, `growth_buyer_lifetime_value`
and `commercial_product_performance`. They read gold, which `transform_gold` keeps current
through the day, so nothing here waits for ingestion.

**Schedule:** every day at 20:00 UTC, which is after midnight in all six
markets, so each market's day is complete.

| Task | What it does |
|---|---|
| `dbt.<model>_model_build` | Builds one mart as an Iceberg table |
| `marts_refreshed` | Marks the `marts` asset as refreshed, once every mart above is built |
| `nightly_checks` | For the facts of gold: is every user, shop, product or voucher they name in its dimension? Warns, never fails for what it finds |

**Warnings that are expected** in `nightly_checks`, for example from `fct_orders`
to `dim_users`: orders, payments and parcels arrive within minutes by CDC; a new user,
shop, product or voucher arrives with the next hourly batch, so a few rows can be early.

**To move a mart here or back:** add or remove `{{ config(tags=['daily']) }}`
at the top of its `.sql` file.

**Safe to re-run:** yes. Every mart is rebuilt in full.
"""

MODEL_TASK_DOC = """
One dbt command, run by Cosmos against the Spark SQL endpoint: it builds the mart the task id
names (`dbt build --select <model>`).

What each mart contains is described in `dbt/models/marts/_marts__models.yml`. The log of this
task has dbt's own output.
"""

DBT_BUILD_DOC = """
One `dbt build` for all models of this DAG, against the Spark SQL endpoint. dbt decides
the order, builds five models at a time and checks a critical one before anything
reads from it.

**If a model fails,** the others go on, except those that need it. The task then fails and
Airflow tries it again by itself, twice. Such a retry (`dbt retry`) repeats only what failed
or was skipped. In the log, search for `ERROR` or `FAIL` to find the model.

**Clearing this task** builds everything again.

It takes every slot of the `spark` pool, so silver does not change while it reads it.
What each model contains is described in the `_*__models.yml` files under `dbt/models`.
"""

GOLD_REFRESHED_DOC = """
Runs once `dbt_build` has built every model and the checks have passed. It notes when the
run was asked for: the next batch load compares that with the last change to silver to
decide whether gold has to be rebuilt.

It also emits the `gold`, `marts` and `serving` assets. If any model fails, none of
them is emitted.
"""

MARTS_REFRESHED_DOC = """
Does no work of its own. It runs once every nightly mart is built, and emits the `marts` asset. If a mart fails, the asset is not
emitted.

`transform_gold` emits the same asset for the marts it builds. The asset's events
show which of the two DAGs refreshed it.
"""

NIGHTLY_CHECKS_DOC = """
Runs every dbt test that only warns (`severity: warn`), in one dbt command:

- **Relationships:** 28 checks that each user, shop, product, voucher and so on named by a fact
  exists in its dimension. The log lists each with the number of rows it found.
- **`model_conventions`:** looks for SQL that makes a run slow or unsafe, such as sorting by a
  calculated time. The log names the model.

They run once a night because they cannot stop anything.

**To act on:** a warning from `model_conventions`, or a relationship number that stays or grows
night after night. A few rows are normal there; they are gone once the next batch load has
brought the missing user or product.
"""

DBT_PROJECT = "/opt/platform/dbt"
DBT_BIN = "/opt/venvs/dbt/bin/dbt"
# The project is mounted read-only; dbt's output is kept on a volume.
DBT_STATE = Path("/opt/platform/state/dbt")
NIGHTLY_CHECKS = DBT_STATE / "nightly_checks"
GOLD_BUILD = DBT_STATE / "gold_build"
# Models built, or checks run, at the same time in the gold build. More would not be faster on
# this machine: with five, Spark's four cores are busy and all eight CPUs are taken.
GOLD_THREADS = 5
# The tests that never fail a run. Nothing waits for them, so they run once a night.
WARN_ONLY = "config.severity:warn"


# Any one source with something new triggers a run.
any_source_changed = functools.reduce(operator.or_, [silver_asset(name) for name in load_sources()])


class DbtBuild(BaseOperator):
    """Builds and tests a selection of dbt models in one dbt process.

    An automatic retry repeats only what failed in the attempt before it, which dbt reads
    from the results it left in `state`.
    """

    def __init__(self, *, select: list[str], exclude: list[str], threads: int, state: Path, **kwargs) -> None:
        super().__init__(**kwargs)
        self.select = select
        self.exclude = exclude
        self.threads = threads
        self.state = str(state)
        self.hook = SubprocessHook()

    def execute(self, context) -> None:
        results = Path(self.state) / "run_results.json"
        ti = context["ti"]
        # Airflow raises max_tries when a task is cleared, so this is true for the first
        # attempt of a run and for the first one after clearing. Both build everything.
        if ti.max_tries - ti.try_number >= self.retries - 1:
            results.unlink(missing_ok=True)
        # An attempt that was killed leaves no results: then everything is built too.
        command = ["retry"] if results.exists() else ["build", "--select", *self.select, "--exclude", *self.exclude]
        exit_code = self.hook.run_command(
            [DBT_BIN, *command, "--threads", str(self.threads)]
            + ["--target-path", self.state, "--log-path", str(DBT_STATE / "logs")],
            cwd=DBT_PROJECT,
        ).exit_code
        if results.exists():
            built = [r for r in json.loads(results.read_text())["results"] if r["unique_id"].startswith("model.")]
            slowest = sorted(built, key=lambda r: r["execution_time"], reverse=True)[:10]
            self.log.info("Slowest models: %s", ", ".join(f"{r['unique_id'].split('.')[-1]} {r['execution_time']:.0f} s" for r in slowest))
        if exit_code:
            raise RuntimeError("dbt reported errors: see the lines with ERROR or FAIL above.")

    def on_kill(self) -> None:
        self.hook.send_sigterm()


def dbt_models(select: list[str]) -> DbtTaskGroup:
    """The dbt models matching a selection, one Airflow task each."""
    operator_args = {
        # dbt queries run on the Spark cluster. Each task takes one of the pool's slots,
        # so that a few models are built at a time.
        "pool": SPARK_POOL,
        # Ahead of ingestion tasks waiting for the slots, so that a dbt run
        # goes through in one piece. Switching between dbt and a Spark job
        # costs up to two minutes each way, while the cluster's one executor
        # changes hands.
        "priority_weight": 10,
        "weight_rule": "absolute",
        # A mistake in the SQL is not transient, but the SQL endpoint restarting its
        # Spark application is, and it can take a task with it.
        "retries": 2,
        "doc_md": MODEL_TASK_DOC,
    }
    return DbtTaskGroup(
        group_id="dbt",
        project_config=ProjectConfig(dbt_project_path=DBT_PROJECT, install_dbt_deps=False),
        profile_config=ProfileConfig(
            profile_name="edp",
            target_name="prod",
            profiles_yml_filepath=f"{DBT_PROJECT}/profiles.yml",
        ),
        # dbt lives in its own virtualenv, so Cosmos calls it as a program
        # rather than importing it into Airflow.
        execution_config=ExecutionConfig(dbt_executable_path=DBT_BIN, invocation_mode=InvocationMode.SUBPROCESS),
        render_config=RenderConfig(
            # Staging models are ephemeral: they are compiled into the models
            # that use them and have nothing of their own to run.
            select=select,
            # A mart's tests, if it is given any, run in the mart's own task.
            test_behavior=TestBehavior.BUILD,
            emit_datasets=False,
            dbt_executable_path=DBT_BIN,
            invocation_mode=InvocationMode.SUBPROCESS,
        ),
        operator_args=operator_args,
    )


with DAG(
    dag_id="transform_marts_daily",
    description="dbt models for the marts that are rebuilt once a night, and the checks that only warn.",
    schedule="0 20 * * *",
    start_date=datetime(2026, 1, 1),
    catchup=False,
    max_active_runs=1,
    default_args=DEFAULT_ARGS,
    tags=["transform", "dbt"],
    doc_md=DAILY_DAG_DOC,
):
    # The marts do not depend on each other, so there is no last one to carry
    # the asset. On each of them it would be emitted once per mart.
    dbt_models(select=["tag:daily"]) >> EmptyOperator(
        task_id="marts_refreshed", outlets=[MARTS_ASSET], doc_md=MARTS_REFRESHED_DOC
    )

    @task(pool=SPARK_POOL, pool_slots=SPARK_POOL_SLOTS, doc_md=NIGHTLY_CHECKS_DOC)
    def nightly_checks() -> None:
        """Run every test that only warns, in one dbt command."""
        subprocess.run(
            [DBT_BIN, "test", "--select", WARN_ONLY, "--threads", str(SPARK_POOL_SLOTS)]
            + ["--target-path", str(NIGHTLY_CHECKS), "--log-path", str(DBT_STATE / "logs")],
            cwd=DBT_PROJECT,
            check=True,
        )

    nightly_checks()


with DAG(
    dag_id="transform_gold",
    description="dbt models and tests for gold, marts and serving, triggered when silver has changed.",
    schedule=any_source_changed,
    start_date=datetime(2026, 1, 1),
    catchup=False,
    max_active_runs=1,
    default_args=DEFAULT_ARGS,
    tags=["transform", "dbt"],
    doc_md=DAG_DOC,
):
    models = DbtBuild(
        task_id="dbt_build",
        select=["path:models/gold", "path:models/marts", "path:models/serving"],
        exclude=["tag:daily", WARN_ONLY],
        threads=GOLD_THREADS,
        state=GOLD_BUILD,
        pool=SPARK_POOL,
        pool_slots=SPARK_POOL_SLOTS,
        # Ahead of ingestion tasks that wait for the slots.
        priority_weight=10,
        weight_rule="absolute",
        # A run takes about ten minutes. After a change to the SQL of the facts it rebuilds them
        # in full, which takes much longer.
        execution_timeout=timedelta(hours=2),
        doc_md=DBT_BUILD_DOC,
    )

    @task(outlets=[GOLD_ASSET, MARTS_ASSET, SERVING_ASSET], doc_md=GOLD_REFRESHED_DOC)
    def gold_refreshed(dag_run=None) -> None:
        """Note from which moment on gold is up to date."""
        # The moment the run was asked for. Unlike its start, this stays the same
        # when a failed task of the run is cleared and run again later.
        record_gold_built(dag_run.run_after)

    models >> gold_refreshed()
