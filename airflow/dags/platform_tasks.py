"""Building blocks shared by the platform's DAGs. Not a DAG file itself."""

from __future__ import annotations

from datetime import timedelta

import yaml
from airflow.providers.apache.spark.operators.spark_submit import SparkSubmitOperator
from airflow.sdk import Asset, AssetAlias

from gold_refresh import gold_is_due, record_gold_requested

SPARK_JOBS = "/opt/platform/spark/jobs"
INGESTION_CONFIG = "/opt/platform/ingestion/sources.yml"

# Every task that uses the Spark cluster, dbt included, takes slots from this
# pool. A nightly mart takes one slot, so a few are built side by side. The gold build
# and every Spark job take them all: a Spark job needs the cluster's one executor to
# itself, and silver must not change while dbt reads it. The number is also in compose/airflow.yml, which
# creates the pool; with fewer slots there than here, Spark jobs would never start.
SPARK_POOL = "spark"
SPARK_POOL_SLOTS = 5

DEFAULT_ARGS = {
    "owner": "data-platform",
    "retries": 2,
    "retry_delay": timedelta(minutes=2),
    # A healthy task finishes in a minute or two. Stop one that hangs so its
    # retry can run.
    "execution_timeout": timedelta(minutes=30),
}


def load_sources() -> dict:
    with open(INGESTION_CONFIG) as f:
        return yaml.safe_load(f)["sources"]


def source_methods(source: dict) -> list[str]:
    """The ingestion methods a source uses."""
    return sorted({spec.get("method", "batch") for spec in source["tables"].values()})


def silver_asset(source: str) -> Asset:
    """Marks that a source's silver tables hold changes gold has to be rebuilt for."""
    return Asset(f"silver_{source}")


def announce_silver(source: str, method: str, methods: list[str]) -> dict:
    """Arguments that let a silver task start gold, but only when that is worth it.

    A task that names an asset as its outlet marks it every time it succeeds.
    One that names an alias marks only what it adds to it while it runs, so a
    load that found nothing new stays silent and gold is not rebuilt.
    """
    alias = AssetAlias(f"silver_{source}_{method}_changes")

    def announce(context, result=None) -> None:
        due, reason = gold_is_due(source, methods, method)
        print(f"{'Asking for a gold build' if due else 'Not asking for a gold build'}: {reason}.")
        if due:
            context["outlet_events"][alias].add(silver_asset(source))
            record_gold_requested()

    return {"outlets": [alias], "post_execute": announce}


# One asset for each layer dbt builds. transform_gold refreshes all three, and
# transform_marts_daily refreshes marts again with the nightly ones.
GOLD_ASSET = Asset("gold")
MARTS_ASSET = Asset("marts")
SERVING_ASSET = Asset("serving")


def spark_job(task_id: str, script: str, args: list[str], **kwargs) -> SparkSubmitOperator:
    """Submit one of the platform's Spark jobs to the cluster.

    The driver runs in the Airflow scheduler container; executors run on the
    Spark worker. Connection details and catalog settings come from the
    container environment and /opt/spark/conf.
    """
    return SparkSubmitOperator(
        task_id=task_id,
        conn_id="spark_default",
        application=f"{SPARK_JOBS}/{script}",
        application_args=args,
        name=f"{script.removesuffix('.py')} {' '.join(args)}",
        driver_memory="512m",
        conf={"spark.ui.enabled": "false"},
        pool=SPARK_POOL,
        pool_slots=SPARK_POOL_SLOTS,
        **kwargs,
    )
