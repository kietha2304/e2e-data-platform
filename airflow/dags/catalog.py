"""Catalog DAG: keeps DataHub up to date after each dbt run."""

from __future__ import annotations

import os
from datetime import datetime

from airflow.providers.standard.operators.bash import BashOperator
from airflow.sdk import DAG, task

from platform_tasks import DEFAULT_ARGS, GOLD_ASSET

DATAHUB = "/opt/venvs/datahub/bin"
RECIPES = "/opt/platform/datahub/recipes"

DAG_DOC = """
### DataHub catalog refresh

Loads metadata and lineage into DataHub so the catalog matches what the
pipelines just built.

**Schedule:** runs after every successful `transform_gold` run.

| Task | What it does |
|---|---|
| `datahub_enabled` | Skips the whole run when DataHub is switched off (`DATAHUB_LINEAGE_ENABLED=false` in `.env`) |
| `source_database` | Tables, columns and keys of the source Postgres |
| `kafka_topics` | The Kafka topics Debezium writes to |
| `lakehouse` | Every bronze, silver, gold and marts table, read from the Polaris catalog |
| `dbt` | dbt models with their descriptions, tests and latest test results, and the lineage from silver to gold and marts |
| `ingestion_lineage` | The lineage from each source table through Kafka and bronze to silver |

The steps run one after another. Each of the first four is a recipe in
`datahub/recipes`; run one by hand with `datahub ingest -c <recipe>`.

**Safe to re-run:** yes. Tables that no longer exist are removed from the catalog.
"""

ENABLED_DOC = """
Checks whether DataHub is in use. Returns false, which skips every later task,
when `DATAHUB_LINEAGE_ENABLED=false` in `.env`. That is the setting to use when
the `datahub` profile is not running.
"""

RECIPE_DOCS = {
    "postgres_shop.yml": """
Runs the `postgres_shop.yml` recipe: reads the source database's tables, columns
and keys into DataHub, with the read-only ingestion account.
""",
    "kafka_cdc.yml": """
Runs the `kafka_cdc.yml` recipe: registers the CDC topics in DataHub. It reports
two warnings about missing schemas because the events are plain JSON with no
schema registry; they are expected.
""",
    "iceberg_lakehouse.yml": """
Runs the `iceberg_lakehouse.yml` recipe: reads every lakehouse table and its
columns from the Polaris catalog, with the read-only catalog account.
""",
    "dbt.yml": """
Runs the `dbt.yml` recipe: reads the files `transform_gold` published
(manifest, catalog, test results) and loads the dbt models, their descriptions,
tests and results, and the silver to gold to marts lineage.
""",
}

LINEAGE_DOC = """
Runs `datahub/emit_ingestion_lineage.py`.

The Spark ingestion jobs do not report lineage themselves, so this derives it
from `ingestion/sources.yml`: source table to bronze to silver for batch tables,
and source table to Kafka topic to bronze to silver for CDC tables.
"""


def ingest(task_id: str, recipe: str) -> BashOperator:
    return BashOperator(
        task_id=task_id,
        bash_command=f"{DATAHUB}/datahub ingest -c {RECIPES}/{recipe}",
        doc_md=RECIPE_DOCS[recipe],
    )


with DAG(
    dag_id="catalog_datahub",
    description="Metadata and lineage ingestion into DataHub, triggered by the dbt run.",
    schedule=[GOLD_ASSET],
    start_date=datetime(2026, 1, 1),
    catchup=False,
    max_active_runs=1,
    default_args=DEFAULT_ARGS,
    tags=["catalog", "datahub"],
    doc_md=DAG_DOC,
):

    @task.short_circuit(doc_md=ENABLED_DOC)
    def datahub_enabled() -> bool:
        return os.environ.get("AIRFLOW__DATAHUB__ENABLED", "true").lower() == "true"

    lineage = BashOperator(
        task_id="ingestion_lineage",
        bash_command=f"{DATAHUB}/python /opt/platform/datahub/emit_ingestion_lineage.py",
        doc_md=LINEAGE_DOC,
    )

    # One at a time: each step is a separate process and they are not urgent.
    (
        datahub_enabled()
        >> ingest("source_database", "postgres_shop.yml")
        >> ingest("kafka_topics", "kafka_cdc.yml")
        >> ingest("lakehouse", "iceberg_lakehouse.yml")
        >> ingest("dbt", "dbt.yml")
        >> lineage
    )
