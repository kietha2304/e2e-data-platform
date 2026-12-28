"""Maintenance DAG: nightly housekeeping for the lakehouse tables."""

from __future__ import annotations

from datetime import datetime, timedelta

from airflow.sdk import DAG

from platform_tasks import DEFAULT_ARGS, spark_job

DAG_DOC = """
### Lakehouse maintenance

Keeps the Iceberg tables small and fast. Without it the lakehouse keeps every
file it ever wrote: each ingestion run adds small files, and each dbt run
replaces whole tables while the old versions stay in storage.

**Schedule:** nightly at 02:00 UTC.

| Task | What it does |
|---|---|
| `maintain_tables` | For every bronze, silver, gold and marts table: compacts small files, expires old snapshots, deletes files nothing refers to |

**Retention:** bronze and silver keep 7 days of snapshots, so time travel and
rollback reach back 7 days there. Gold, marts and serving keep 1 day, because they are
rewritten all the time and can always be rebuilt from silver. Unreferenced files
are deleted after 3 days. Change these by passing `--snapshot-retention-days`,
`--retention-overrides` or `--orphan-retention-days` to the task below.

**Safe to re-run:** yes.
"""

MAINTAIN_DOC = """
Runs `spark/jobs/maintain_tables.py` on the Spark cluster.

For each table, in order: rewrites small data files into larger ones, rewrites
the manifests, expires snapshots past the retention, and removes files that no
snapshot refers to. One table failing does not stop the others; the task fails
at the end and names the tables that failed.
"""

with DAG(
    dag_id="maintain_lakehouse",
    description="Nightly Iceberg table maintenance: compaction, snapshot expiry, orphan file cleanup.",
    schedule="0 2 * * *",
    start_date=datetime(2026, 1, 1),
    catchup=False,
    max_active_runs=1,
    default_args=DEFAULT_ARGS,
    tags=["maintenance"],
    doc_md=DAG_DOC,
):
    # Compaction time grows with the lakehouse, so this gets a longer limit.
    spark_job(
        "maintain_tables",
        "maintain_tables.py",
        [],
        execution_timeout=timedelta(hours=2),
        doc_md=MAINTAIN_DOC,
    )
