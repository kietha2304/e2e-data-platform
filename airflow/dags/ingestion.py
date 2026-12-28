"""Ingestion DAGs, generated from ingestion/sources.yml.

Each source gets up to two DAGs:

  ingest_<source>_batch   source database -> bronze -> silver, for batch tables
  ingest_<source>_cdc     Kafka change events -> bronze -> silver, for cdc tables

To add a table, edit ingestion/sources.yml. No change is needed here.
"""

from __future__ import annotations

from datetime import datetime, timedelta

from airflow.providers.standard.operators.bash import BashOperator
from airflow.sdk import DAG

from platform_tasks import DEFAULT_ARGS, announce_silver, load_sources, source_methods, spark_job

START_DATE = datetime(2026, 1, 1)
# Every task here weighs the same in the Spark pool, and less than a dbt task
# (airflow/dags/transform.py), so a dbt run in progress is not interrupted.
INGESTION_PRIORITY = {"priority_weight": 1, "weight_rule": "absolute"}
# A routine run takes minutes. The first one loads every existing row, which
# at a million orders takes far longer than the platform's default limit.
LOAD_TIMEOUT = timedelta(hours=3)

BATCH_DAG_DOC = """
### Batch ingestion of `{name}`

Copies the batch tables of the `{name}` source database into the lakehouse and
brings their silver tables up to date.

**Tables:** {tables}

**Schedule:** `{schedule}`. When it finishes and silver holds changes that gold has
not seen, from this load or from the CDC loads before it, it starts
`transform_gold`. When nothing changed it does not, except once after each new
day has begun.

| Task | What it does |
|---|---|
| `bronze` | Reads new and changed rows from the source into `bronze.{name}_<table>`. The first run reads every row, large tables in parallel |
| `silver` | Merges those rows into `silver.{name}_<table>`, one row per primary key, and starts `transform_gold` if there is something new for it |

**Safe to re-run:** yes. A run that finds nothing new writes nothing.

**To add a table:** add it to `ingestion/sources.yml`. This DAG picks it up on its next run.
"""

CDC_DAG_DOC = """
### CDC ingestion of `{name}`

Loads the change events Debezium has captured from the `{name}` source database
into the lakehouse and applies them to the silver tables.

Debezium itself runs all the time and publishes every insert, update and delete
to Kafka within seconds. This DAG is the step that moves those events from Kafka
into the lakehouse, so silver is at most one schedule interval behind the source.

**Tables:** {tables}

**Schedule:** `{schedule}`, with one run just before each hourly batch load, so that
the gold build after it has the latest orders. This DAG does not start
`transform_gold` itself; the batch load does. The one exception is a new
install, where the load that completes silver starts the first gold build.

| Task | What it does |
|---|---|
| `connector` | Makes sure the Debezium connector exists, matches the config and is running |
| `bronze` | Appends the change events that arrived since the last run to `bronze.{name}_<table>_cdc`. A table's first run also loads the rows it already holds, straight from the source |
| `silver` | Applies them, in order, to `silver.{name}_<table>`; deleted rows are kept and flagged |

**Safe to re-run:** yes. Each table continues from where the last run stopped.

**The first run** takes much longer than the rest: it loads every existing row.

**To add a table:** see "Add a CDC table" in the README.
"""

BATCH_BRONZE_DOC = """
Runs `spark/jobs/ingest_batch.py` on the Spark cluster.

For a table with a `watermark_column`, it reads the rows changed since the
newest value already loaded. For a table without one, it reads the whole table
and works out what changed, including rows that were deleted. Either way it
appends only row versions bronze does not have yet.
"""

BATCH_SILVER_DOC = """
Runs `spark/jobs/build_silver.py --method batch` on the Spark cluster.

Takes the bronze rows that arrived since its last run, keeps the latest version
of each primary key and merges it into silver.

Afterwards it decides whether gold has to be rebuilt, and logs why. It emits the
asset that starts `transform_gold` if silver, batch or CDC, has changed since the
last gold build, or if a new day has begun since.
"""

CONNECTOR_DOC = """
Runs `ingestion/connector.py`.

Creates the Debezium connector if it is missing, updates it if the list of cdc
tables in `ingestion/sources.yml` changed, and fails if the connector is not
running afterwards. If this task fails, CDC capture has stopped: check
`make cdc-status` and the `kafka-connect` logs.
"""

CDC_BRONZE_DOC = """
Runs `spark/jobs/ingest_cdc.py` on the Spark cluster.

Reads everything that has arrived on each table's Kafka topic since the last
run and appends it, unchanged, to the table's bronze change log. Its position
in each topic is kept in a checkpoint, so no event is read twice or skipped.

Debezium captures changes only. The rows a table already held are read once,
by this task on the table's first run, straight from the source database and
in parallel. They are stored as snapshot events (`op = r`) that every captured
change overrides.
"""

CDC_SILVER_DOC = """
Runs `spark/jobs/build_silver.py --method cdc` on the Spark cluster.

Applies the new change events to silver in the order the source made them. A
deleted row stays in silver with `_is_deleted = true`. It notes whether anything
changed; the next batch load uses that to decide whether gold is rebuilt.
"""


def describe_tables(source: dict, method: str) -> str:
    """A readable list of one method's tables, for the DAG documentation."""
    names = []
    for table, spec in source["tables"].items():
        if spec.get("method", "batch") != method:
            continue
        if method == "batch":
            how = f"incremental on `{spec['watermark_column']}`" if spec.get("watermark_column") else "full reload"
            names.append(f"`{table}` ({how})")
        else:
            names.append(f"`{table}`")
    return ", ".join(names)


for name, source in load_sources().items():
    schedules = source.get("schedule", {})
    used = {spec.get("method", "batch") for spec in source["tables"].values()}

    if "batch" in used:
        batch_schedule = schedules.get("batch", "@hourly")
        with DAG(
            dag_id=f"ingest_{name}_batch",
            description=f"Batch ingestion of {name}: source database to bronze, then silver.",
            schedule=batch_schedule,
            start_date=START_DATE,
            catchup=False,
            max_active_runs=1,
            default_args={**DEFAULT_ARGS, **INGESTION_PRIORITY},
            tags=["ingestion", "batch", name],
            doc_md=BATCH_DAG_DOC.format(name=name, schedule=batch_schedule, tables=describe_tables(source, "batch")),
        ):
            bronze = spark_job(
                "bronze", "ingest_batch.py", ["--source", name],
                execution_timeout=LOAD_TIMEOUT, doc_md=BATCH_BRONZE_DOC,
            )
            silver = spark_job(
                "silver",
                "build_silver.py",
                ["--source", name, "--method", "batch"],
                **announce_silver(name, "batch", source_methods(source)),
                execution_timeout=LOAD_TIMEOUT,
                doc_md=BATCH_SILVER_DOC,
            )
            bronze >> silver

    if "cdc" in used:
        cdc_schedule = schedules.get("cdc", "*/10 * * * *")
        with DAG(
            dag_id=f"ingest_{name}_cdc",
            description=f"CDC ingestion of {name}: Debezium change events to bronze, then silver.",
            schedule=cdc_schedule,
            start_date=START_DATE,
            catchup=False,
            # Two runs at once would fight over the streaming checkpoint.
            max_active_runs=1,
            default_args={**DEFAULT_ARGS, **INGESTION_PRIORITY},
            tags=["ingestion", "cdc", name],
            doc_md=CDC_DAG_DOC.format(name=name, schedule=cdc_schedule, tables=describe_tables(source, "cdc")),
        ):
            connector = BashOperator(
                task_id="connector",
                bash_command=f"python /opt/platform/ingestion/connector.py --source {name}",
                doc_md=CONNECTOR_DOC,
            )
            bronze = spark_job(
                "bronze", "ingest_cdc.py", ["--source", name],
                execution_timeout=LOAD_TIMEOUT, doc_md=CDC_BRONZE_DOC,
            )
            silver = spark_job(
                "silver",
                "build_silver.py",
                ["--source", name, "--method", "cdc"],
                **announce_silver(name, "cdc", source_methods(source)),
                execution_timeout=LOAD_TIMEOUT,
                doc_md=CDC_SILVER_DOC,
            )
            connector >> bronze >> silver
