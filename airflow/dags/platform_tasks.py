"""Building blocks shared by the platform's DAGs. Not a DAG file itself."""

from __future__ import annotations

from datetime import timedelta

import yaml
from airflow.providers.apache.spark.operators.spark_submit import SparkSubmitOperator
from airflow.sdk import Asset

SPARK_JOBS = "/opt/platform/spark/jobs"
INGESTION_CONFIG = "/opt/platform/ingestion/sources.yml"

# Every task that uses the Spark cluster, dbt included, takes a slot from this
# pool. It has one slot, so heavy work never overlaps.
SPARK_POOL = "spark"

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


def silver_asset(source: str, method: str) -> Asset:
    """Marks that a source's silver tables were refreshed by one ingestion method."""
    return Asset(f"silver_{source}_{method}")


GOLD_ASSET = Asset("gold")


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
        **kwargs,
    )
