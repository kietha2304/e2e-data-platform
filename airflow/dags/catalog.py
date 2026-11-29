"""Catalog DAG: keeps DataHub up to date after each dbt run."""

from __future__ import annotations

import os
from datetime import datetime

from airflow.providers.standard.operators.bash import BashOperator
from airflow.sdk import DAG, task

from platform_tasks import DEFAULT_ARGS, GOLD_ASSET

DATAHUB = "/opt/venvs/datahub/bin"
RECIPES = "/opt/platform/datahub/recipes"
ENRICH = f"{DATAHUB}/python /opt/platform/datahub/enrich_catalog.py"

# DATAHUB_LINEAGE_ENABLED in .env. When it is false the DAG has no schedule.
DATAHUB_ENABLED = os.environ.get("AIRFLOW__DATAHUB__ENABLED", "true").lower() == "true"

DAG_DOC = """
### DataHub catalog refresh

Loads metadata into DataHub so the catalog matches what the pipelines just
built: what exists, what it means, who owns it and where it comes from.

**Schedule:** runs after every successful `transform_gold` run. When DataHub is
switched off (`DATAHUB_LINEAGE_ENABLED=false` in `.env`) it has no schedule and
does not run.

| Task | What it does |
|---|---|
| `datahub_enabled` | Skips the whole run if it is started by hand while DataHub is switched off |
| `organisation` | The business areas (domains), the teams and people who own data, and the tags |
| `glossary` | The business glossary: what each term means and how each metric is calculated |
| `source_database` | Tables, columns, keys and descriptions of the source Postgres |
| `kafka_topics` | The Kafka topics Debezium writes to |
| `lakehouse` | Every bronze, silver, gold and marts table with its columns and statistics, read from the Polaris catalog |
| `dbt` | dbt models with their descriptions, owners, glossary terms, tests and latest test results, and the lineage from silver to gold and marts |
| `enrichment` | What connects the above: lineage from each source column through Kafka and bronze to silver, the owner and domain of every table, and how tables join |

The steps run one after another. Everything they load is defined in this
repository: the glossary and the organisation in `datahub/metadata`, table and
column descriptions in the source schema and the dbt `.yml` files. Nothing is
edited by hand in DataHub; a change made there is overwritten by the next run.

**Safe to re-run:** yes. Tables that no longer exist are removed from the catalog.
"""

ENABLED_DOC = """
Checks whether DataHub is in use. Returns false, which skips every later task,
when `DATAHUB_LINEAGE_ENABLED=false` in `.env`. That is the setting to use when
the `datahub` profile is not running. With that setting the DAG is not scheduled
either, so this only matters for a run started by hand.
"""

ORGANISATION_DOC = """
Runs `datahub/enrich_catalog.py organisation`.

Creates or updates, from `datahub/metadata/catalog.yml`: the nine domains
(Sales, Customers, Finance and so on), the teams and the people in them, and
the tags (`pii`, the four layers, `cdc` and `batch`). The company is invented;
the teams and people exist so that ownership in the catalog reads like a real one.

It runs first because the later tasks refer to these domains, teams and tags.
"""

RECIPE_DOCS = {
    "glossary.yml": """
Runs the `glossary.yml` recipe: loads the business glossary from
`datahub/metadata/glossary.yml`. It holds about forty business terms, grouped
by area, and about thirty metrics, each with its definition, its formula and
the mart column that reports it. To change what a term means, edit that file.
""",
    "postgres_shop.yml": """
Runs the `postgres_shop.yml` recipe: reads the source database's tables, columns,
primary and foreign keys into DataHub, with the read-only ingestion account. The
descriptions come from the `COMMENT` statements in `postgres/prod/init/01-schema.sql`.
""",
    "kafka_cdc.yml": """
Runs the `kafka_cdc.yml` recipe: registers the CDC topics in DataHub. It reports
warnings about missing schemas because the events are plain JSON with no schema
registry; they are expected.
""",
    "iceberg_lakehouse.yml": """
Runs the `iceberg_lakehouse.yml` recipe: reads every lakehouse table and its
columns from the Polaris catalog, with the read-only catalog account. It also
loads row counts, null counts and value ranges per column, taken from the
statistics Iceberg keeps about its files, so no table is scanned.
""",
    "dbt.yml": """
Runs the `dbt.yml` recipe: reads the files `transform_gold` published
(manifest, catalog, test results) and loads the dbt models with their
descriptions, tests and results, and the lineage from silver to gold and marts,
column by column. Each model's owner and domain, and the glossary term of each
column, come from the `meta` entries in the dbt `.yml` files.
""",
}

ENRICHMENT_DOC = """
Runs `datahub/enrich_catalog.py datasets`. It adds what no single system knows.

For every table in `ingestion/sources.yml`:

- lineage from the source table through Kafka and bronze to silver, column by
  column. The Spark ingestion jobs do not report lineage themselves.
- the domain, owner, tags and glossary terms of the source table and its copies,
  from `datahub/metadata/catalog.yml`. Columns with personal data are tagged `pii`.
- how silver tables join, taken from the foreign keys of the source database.

For every gold and marts model: its domain, owner and layer tag, and how models
join, taken from the dbt relationship tests.

It runs last because it attaches metadata to tables the earlier tasks loaded.
"""


def ingest(task_id: str, recipe: str) -> BashOperator:
    return BashOperator(
        task_id=task_id,
        bash_command=f"{DATAHUB}/datahub ingest -c {RECIPES}/{recipe}",
        doc_md=RECIPE_DOCS[recipe],
    )


with DAG(
    dag_id="catalog_datahub",
    description="Metadata, glossary, ownership and lineage for DataHub, triggered by the dbt run.",
    schedule=[GOLD_ASSET] if DATAHUB_ENABLED else None,
    start_date=datetime(2026, 1, 1),
    catchup=False,
    max_active_runs=1,
    default_args=DEFAULT_ARGS,
    tags=["catalog", "datahub"],
    doc_md=DAG_DOC,
):

    @task.short_circuit(doc_md=ENABLED_DOC)
    def datahub_enabled() -> bool:
        return DATAHUB_ENABLED

    organisation = BashOperator(task_id="organisation", bash_command=f"{ENRICH} organisation", doc_md=ORGANISATION_DOC)
    enrichment = BashOperator(task_id="enrichment", bash_command=f"{ENRICH} datasets", doc_md=ENRICHMENT_DOC)

    # One at a time: each step is a separate process and they are not urgent.
    (
        datahub_enabled()
        >> organisation
        >> ingest("glossary", "glossary.yml")
        >> ingest("source_database", "postgres_shop.yml")
        >> ingest("kafka_topics", "kafka_cdc.yml")
        >> ingest("lakehouse", "iceberg_lakehouse.yml")
        >> ingest("dbt", "dbt.yml")
        >> enrichment
    )
