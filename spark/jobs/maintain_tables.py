"""Lakehouse maintenance: keeps Iceberg tables small and fast.

For every table in the given namespaces:

  1. Compact small data files. Streaming and frequent merges write many.
  2. Rewrite manifests, so query planning stays quick.
  3. Expire old snapshots. Until then, every replaced file stays in storage;
     dbt replaces each gold table on every run.
  4. Delete files that no snapshot refers to any more.

Time travel and rollback only reach back as far as the snapshot retention.
Bronze and silver keep 7 days. Gold, marts and serving keep 1 day: a table that is
rebuilt in full every hour leaves a full copy behind each time, and they can
always be rebuilt from silver.

Usage:  spark-submit maintain_tables.py [--namespaces bronze,silver,gold,marts,serving]
                                        [--snapshot-retention-days 7]
                                        [--retention-overrides gold=1,marts=1,serving=1]
                                        [--orphan-retention-days 3]
"""

from __future__ import annotations

import argparse
from datetime import datetime, timedelta, timezone

from pyspark.sql import SparkSession

from common import get_logger

log = get_logger("maintain_tables")

# Always keep this many snapshots, however old.
MIN_SNAPSHOTS_TO_KEEP = 3


def cutoff(days: int) -> str:
    """A timestamp literal for `days` ago. The procedures only accept literals."""
    moment = datetime.now(timezone.utc) - timedelta(days=days)
    return f"TIMESTAMP '{moment:%Y-%m-%d %H:%M:%S}'"


def maintain(spark: SparkSession, catalog: str, table: str, snapshot_days: int, orphan_days: int) -> None:
    compacted = spark.sql(
        f"CALL {catalog}.system.rewrite_data_files(table => '{table}', options => MAP('min-input-files', '5'))"
    ).first()
    spark.sql(f"CALL {catalog}.system.rewrite_manifests(table => '{table}')")
    expired = spark.sql(
        f"CALL {catalog}.system.expire_snapshots(table => '{table}', "
        f"older_than => {cutoff(snapshot_days)}, retain_last => {MIN_SNAPSHOTS_TO_KEEP})"
    ).first()
    # Files newer than the cutoff may belong to a write that has not committed
    # yet, so the retention must stay well above the longest job.
    # prefix_listing lists files through Iceberg's own S3 client; the default
    # goes through Hadoop, which has no S3 driver installed here.
    orphans = spark.sql(
        f"CALL {catalog}.system.remove_orphan_files(table => '{table}', "
        f"older_than => {cutoff(orphan_days)}, prefix_listing => true)"
    ).count()
    log.info(
        "%s: compacted %d file(s) into %d, expired %d data file(s), removed %d orphan file(s)",
        table,
        compacted["rewritten_data_files_count"],
        compacted["added_data_files_count"],
        expired["deleted_data_files_count"],
        orphans,
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--namespaces", default="bronze,silver,gold,marts,serving")
    parser.add_argument("--snapshot-retention-days", type=int, default=7)
    parser.add_argument(
        "--retention-overrides", default="gold=1,marts=1,serving=1",
        help="snapshot retention in days for single namespaces, as namespace=days,...",
    )
    parser.add_argument("--orphan-retention-days", type=int, default=3)
    args = parser.parse_args()

    overrides = {
        namespace: int(days)
        for namespace, days in (item.split("=") for item in args.retention_overrides.split(",") if item)
    }

    spark = SparkSession.builder.appName("maintain_tables").getOrCreate()
    catalog = spark.conf.get("spark.sql.defaultCatalog")
    failed = []
    try:
        for namespace in args.namespaces.split(","):
            for row in spark.sql(f"SHOW TABLES IN {namespace}").collect():
                table = f"{namespace}.{row['tableName']}"
                try:
                    snapshot_days = overrides.get(namespace, args.snapshot_retention_days)
                    maintain(spark, catalog, table, snapshot_days, args.orphan_retention_days)
                except Exception:
                    log.exception("%s failed", table)
                    failed.append(table)
    finally:
        spark.stop()
    if failed:
        raise SystemExit(f"Failed tables: {', '.join(failed)}")


if __name__ == "__main__":
    main()
