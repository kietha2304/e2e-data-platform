"""Gold layer: dbt builds the gold and marts tables from silver and tests them.

Cosmos renders the dbt project as Airflow tasks. Every model gets a `run` task
followed by a `test` task, wired in dbt's own dependency order, so a failing
model or test shows up on its own and can be retried on its own. Models that
depend on it wait.

Runs once a source's batch tables and its CDC tables have both been refreshed
since the last run. CDC refreshes every few minutes and batch hourly, so in
practice gold is rebuilt right after each hourly batch load. On a new install
this also keeps dbt from starting before silver is complete.
"""

from __future__ import annotations

import functools
import json
import operator
import re
import shutil
import subprocess
from datetime import datetime
from pathlib import Path

from airflow.sdk import DAG, task
from cosmos import DbtTaskGroup, ExecutionConfig, ProfileConfig, ProjectConfig, RenderConfig
from cosmos.constants import InvocationMode, TestBehavior

from platform_tasks import DEFAULT_ARGS, GOLD_ASSET, SPARK_POOL, load_sources, silver_asset

DAG_DOC = """
### Gold layer (dbt)

Builds the `gold` and `marts` tables from silver with dbt, and tests them.

**Schedule:** runs once a source's batch tables and its CDC tables have both
been refreshed since the last run. In practice that is right after each hourly
batch load.

| Task | What it does |
|---|---|
| `dbt.<model>.run` | Builds one model as an Iceberg table |
| `dbt.<model>.test` | Runs that model's own checks (unique, not null, accepted values) |
| `dbt.relationships_..._test` | A check that compares two models, run once both are built |
| `dbt_docs` | Publishes the model catalog and this run's test results for DataHub |

The tasks follow dbt's dependency order: a model waits for the models it reads
from, and for their tests. When `dbt_docs` finishes, `catalog_datahub` starts.

**Warnings that are expected:** the two checks between facts and dimensions
(`fct_orders` to `dim_customers`, `fct_order_items` to `dim_products`) warn
rather than fail. Orders arrive by CDC within minutes; a new customer or
product arrives with the hourly batch, so a few rows can be early.

**To add a model:** add the `.sql` file under `dbt/models`. Its tasks appear
here on their own.

**Safe to re-run:** yes. Every model is rebuilt in full.
"""

MODEL_TASK_DOC = """
One dbt command, run by Cosmos against the Spark SQL endpoint. The task id names
the model:

- `<model>.run` builds the model's table (`dbt run --select <model>`).
- `<model>.test` runs the checks defined for that model.
- `relationships_..._test` runs one check that spans two models.

What each model contains is described in `dbt/models/gold/_gold__models.yml`
and `dbt/models/marts/_marts__models.yml`, and shown in DataHub. The log of
this task has dbt's own output, including the failing rows' count for a test.
"""

DOCS_TASK_DOC = """
Publishes what DataHub ingests, into the `dbt-state` volume:

- `manifest.json` and `catalog.json`, from `dbt docs generate`
- `run_results_build.json`, the test results of this run. Each dbt task above
  writes its own result file; this task combines them into one.

Emits the `gold` asset, which starts `catalog_datahub`.
"""

DBT_PROJECT = "/opt/platform/dbt"
DBT_BIN = "/opt/venvs/dbt/bin/dbt"
# The project is mounted read-only; dbt's output is kept on a volume.
DBT_STATE = Path("/opt/platform/state/dbt")
RESULT_PARTS = DBT_STATE / "run_results_parts"


def results_folder(run_id: str) -> Path:
    """Where one DAG run collects the result files of its dbt tasks."""
    return RESULT_PARTS / re.sub(r"[^A-Za-z0-9_.-]", "_", run_id)


def keep_run_results(project_dir: str, context=None, **_) -> None:
    """Called by Cosmos after each dbt command.

    Each task is its own dbt command, run in a temporary copy of the project,
    with its own run_results.json. Keep a copy so that every test result can
    be handed to DataHub at the end of the run.
    """
    produced = Path(project_dir) / "target" / "run_results.json"
    if produced.exists() and context:
        folder = results_folder(context["run_id"])
        folder.mkdir(parents=True, exist_ok=True)
        shutil.copy(produced, folder / f"{context['ti'].task_id}.json")


def silver_refreshed(name: str, source: dict):
    """True once every ingestion method the source uses has refreshed silver."""
    methods = sorted({spec.get("method", "batch") for spec in source["tables"].values()})
    return functools.reduce(operator.and_, [silver_asset(name, method) for method in methods])


# Any one source being fully refreshed triggers a run.
any_source_refreshed = functools.reduce(
    operator.or_, [silver_refreshed(name, source) for name, source in load_sources().items()]
)

with DAG(
    dag_id="transform_gold",
    description="dbt models and tests for gold and marts, one task each, triggered when silver has been refreshed.",
    schedule=any_source_refreshed,
    start_date=datetime(2026, 1, 1),
    catchup=False,
    max_active_runs=1,
    default_args=DEFAULT_ARGS,
    tags=["transform", "dbt"],
    doc_md=DAG_DOC,
):
    models = DbtTaskGroup(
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
            # below and have nothing of their own to run.
            select=["path:models/gold", "path:models/marts"],
            # A model's tests run right after it, before anything that uses it.
            test_behavior=TestBehavior.AFTER_EACH,
            # A test that spans two models (a relationship) gets its own task
            # after both, instead of running once with each of them.
            should_detach_multiple_parents_tests=True,
            emit_datasets=False,
            dbt_executable_path=DBT_BIN,
            invocation_mode=InvocationMode.SUBPROCESS,
        ),
        operator_args={
            # dbt queries run on the Spark cluster, so they share its one slot.
            "pool": SPARK_POOL,
            "callback": keep_run_results,
            # A failed test is not transient, so one retry is enough.
            "retries": 1,
            "doc_md": MODEL_TASK_DOC,
        },
    )

    @task(pool=SPARK_POOL, outlets=[GOLD_ASSET], doc_md=DOCS_TASK_DOC)
    def dbt_docs(run_id: str | None = None) -> None:
        """Publish what DataHub ingests: manifest.json, catalog.json and the
        test results of this run."""
        target = DBT_STATE / "target"
        target.mkdir(parents=True, exist_ok=True)

        # Each dbt task left its own result file; DataHub reads a single one.
        merged = None
        for part in sorted(results_folder(run_id).glob("*.json")):
            results = json.loads(part.read_text())
            if merged is None:
                merged = results
            else:
                merged["results"].extend(results["results"])
        if merged:
            (target / "run_results_build.json").write_text(json.dumps(merged))
        # Only one run is active at a time, so nothing else needs these files.
        shutil.rmtree(RESULT_PARTS, ignore_errors=True)

        subprocess.run(
            [DBT_BIN, "docs", "generate", "--target-path", str(target), "--log-path", str(DBT_STATE / "logs")],
            cwd=DBT_PROJECT,
            check=True,
        )

    models >> dbt_docs()
