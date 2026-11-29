"""Batch ingestion: source database -> bronze.

Bronze keeps every version of a row exactly once, so running this job again
adds nothing unless the source changed.

  With a watermark column   Read rows changed since the newest value already
                            in bronze, minus a short overlap for transactions
                            that committed late.
  Without one               Read the whole table and compare it with the last
                            known state. Changed rows are appended; rows that
                            disappeared are appended as delete markers.

Usage:  spark-submit ingest_batch.py --source marketplace [--tables customers,products]
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone

from pyspark.sql import DataFrame, SparkSession, Window
from pyspark.sql import functions as F
from pyspark.sql.functions import partitioning
from pyspark.sql.types import TimestampNTZType, TimestampType

from common import (
    Source,
    Table,
    get_logger,
    load_source,
    run_per_table,
    source_descriptions,
    table_exists,
    with_descriptions,
)

log = get_logger("ingest_batch")

# Re-read this much before the watermark. A transaction that started before
# the previous run but committed after it carries an older updated_at.
OVERLAP_MINUTES = 10

# Descriptions of the columns this job adds to the source's own.
BRONZE_COLUMNS = {
    "_op": "upsert for a new row version, delete for a row that disappeared from the source.",
    "_row_hash": "Hash of the row's values. Used to tell whether a row of a fully reloaded table changed.",
    "_ingested_at": "When the run that loaded this row version started.",
}


def append(spark: SparkSession, source: Source, table: Table, rows: DataFrame) -> None:
    target = table.bronze
    if table_exists(spark, target):
        # merge-schema lets a column added at the source flow into bronze. Columns
        # are matched by name, so their order in the DataFrame does not matter.
        rows.writeTo(target).option("merge-schema", "true").option("check-ordering", "false").append()
    else:
        summary, columns = source_descriptions(spark, source, table)
        (
            with_descriptions(rows, {**columns, **BRONZE_COLUMNS})
            .writeTo(target)
            .using("iceberg")
            .partitionedBy(partitioning.days("_ingested_at"))
            .tableProperty("format-version", "2")
            .tableProperty("write.spark.accept-any-schema", "true")
            # A run writes to one day, so shuffling rows by partition first
            # would only funnel them through a single task.
            .tableProperty("write.distribution-mode", "none")
            .tableProperty(
                "comment",
                f"Raw copy of the source table {table.schema}.{table.name}, loaded by batch ingestion. Every version "
                f"of a row is kept once, and rows are only ever added. {summary}".strip(),
            )
            .create()
        )


def incremental_rows(spark: SparkSession, source: Source, table: Table) -> DataFrame:
    """Row versions at the source that bronze does not have yet."""
    watermark, keys, target = table.watermark_column, list(table.primary_key), table.bronze

    lower_bound = None
    if table_exists(spark, target):
        lower_bound = spark.sql(
            f"SELECT DATE_FORMAT(MAX(`{watermark}`) - INTERVAL {OVERLAP_MINUTES} MINUTES, "
            f"'yyyy-MM-dd HH:mm:ss.SSSSSS') FROM {target}"
        ).first()[0]

    where = f"WHERE \"{watermark}\" > TIMESTAMPTZ '{lower_bound}+00'" if lower_bound else ""
    # The first load takes the whole table, in parallel if it is large.
    incoming = source.read_table(spark, table, where)

    if not isinstance(incoming.schema[watermark].dataType, (TimestampType, TimestampNTZType)):
        raise TypeError(f"{table.name}.{watermark} must be a timestamp to be used as a watermark")

    if lower_bound:
        # The overlap re-reads versions already loaded; drop those.
        known = (
            spark.table(target)
            .where(F.col(watermark) > F.expr(f"TIMESTAMP '{lower_bound}'"))
            .select(*keys, watermark)
        )
        columns = incoming.columns
        incoming = incoming.join(known, on=[*keys, watermark], how="left_anti").select(*columns)

    return incoming.withColumn("_op", F.lit("upsert"))


def full_reload_rows(spark: SparkSession, source: Source, table: Table) -> DataFrame:
    """Rows that differ from the last known state, plus markers for deleted rows."""
    keys, target = list(table.primary_key), table.bronze

    snapshot = source.read(spark, f"SELECT * FROM {table.source_relation}")
    snapshot = snapshot.withColumn("_row_hash", F.sha2(F.to_json(F.struct(*snapshot.columns)), 256))

    if not table_exists(spark, target):
        return snapshot.withColumn("_op", F.lit("upsert"))

    snapshot = snapshot.persist()
    if snapshot.isEmpty():
        # An empty read is far more likely a fault than a truly emptied table,
        # and acting on it would mark every row deleted.
        raise RuntimeError(f"{table.source_relation} returned no rows; refusing to mark all rows deleted")

    newest_first = Window.partitionBy(*keys).orderBy(F.col("_ingested_at").desc())
    last_known = (
        spark.table(target)
        .withColumn("_rank", F.row_number().over(newest_first))
        .where("_rank = 1")
        .select(*keys, F.col("_row_hash").alias("_last_hash"), F.col("_op").alias("_last_op"))
    )

    changed = (
        snapshot.join(last_known, on=keys, how="left")
        .where("_last_hash IS NULL OR _last_hash <> _row_hash OR _last_op = 'delete'")
        .drop("_last_hash", "_last_op")
        .withColumn("_op", F.lit("upsert"))
    )
    deleted = (
        last_known.where("_last_op <> 'delete'")
        .join(snapshot.select(*keys), on=keys, how="left_anti")
        .select(*keys)
        .withColumn("_op", F.lit("delete"))
    )
    return changed.unionByName(deleted, allowMissingColumns=True)


def ingest(spark: SparkSession, source: Source, table: Table, ingested_at: str) -> None:
    if table.watermark_column:
        mode, rows = "incremental", incremental_rows(spark, source, table)
    else:
        mode, rows = "full reload", full_reload_rows(spark, source, table)

    rows = rows.withColumn("_ingested_at", F.lit(ingested_at).cast("timestamp")).persist()
    try:
        count = rows.count()
        if count:
            append(spark, source, table, rows)
        # Nothing new means no write, so idle runs leave no empty snapshots.
        log.info("%s (%s): %d new row version(s) -> %s", table.name, mode, count, table.bronze)
    finally:
        rows.unpersist()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", required=True)
    parser.add_argument("--tables", help="comma-separated; default is every batch table of the source")
    args = parser.parse_args()

    source = load_source(args.source)
    tables = source.select("batch", args.tables.split(",") if args.tables else None)

    spark = SparkSession.builder.appName(f"ingest_batch:{source.name}").getOrCreate()
    # One timestamp for the whole run, so a run is easy to find in bronze.
    ingested_at = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S.%f")
    try:
        run_per_table(log, tables, lambda t: ingest(spark, source, t, ingested_at))
    finally:
        spark.stop()


if __name__ == "__main__":
    main()
