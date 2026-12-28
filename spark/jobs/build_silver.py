"""Silver build: bronze -> silver.

Silver holds the current state of each source row: one row per primary key,
typed, with these columns added:

  _is_deleted          true once the row was deleted at the source
  _source_seq          orders changes to a row; a change is applied only if it
                       is not older than what silver already holds
  _source_changed_at   when the source made the change
  _bronze_ingested_at  when the change reached bronze
  _silver_updated_at   when this job last wrote the row

Each run reads the bronze rows committed since the previous run and merges
them. Bronze is only ever appended to, so "since the previous run" is exact:
the silver table records the last bronze snapshot it has read (the property
'edp.bronze-snapshot-id') and the next run reads what was appended after it.
No row is read twice, however large the load before it was.

Usage:  spark-submit build_silver.py --source marketplace [--method batch|cdc|all]
                                     [--tables orders,payments] [--full-refresh]
"""

from __future__ import annotations

import argparse
import json
import os
from datetime import datetime, timezone
from pathlib import Path

from pyspark.sql import Column, DataFrame, SparkSession
from pyspark.sql import functions as F
from pyspark.sql.types import (
    BinaryType,
    BooleanType,
    DataType,
    DateType,
    DecimalType,
    NumericType,
    StringType,
    StructField,
    StructType,
    TimestampNTZType,
    TimestampType,
)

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

log = get_logger("build_silver")

# The bronze snapshot this silver table has been built up to.
SNAPSHOT_PROPERTY = "edp.bronze-snapshot-id"
# The newest _ingested_at it has read. Used only if that snapshot is gone.
WATERMARK_PROPERTY = "edp.bronze-watermark"
# When falling back to the watermark, re-read this much before it, in case a
# bronze write was stamped before the previous run but committed after it.
# Merging is idempotent, so re-reading is safe.
LOOKBACK_MINUTES = 15
# Where this job notes when it last changed silver. airflow/dags/gold_refresh.py
# reads it to decide whether gold has to be rebuilt.
REFRESH_STATE = Path(os.environ.get("REFRESH_STATE", "/opt/platform/state/checkpoints/refresh"))

META_COLUMNS = ["_is_deleted", "_source_seq", "_source_changed_at", "_bronze_ingested_at", "_silver_updated_at"]
# Descriptions of the columns this job adds to the source's own.
META_DESCRIPTIONS = {
    "_is_deleted": "True once the row was deleted at the source. The row keeps its last known values.",
    "_source_seq": "Orders the changes to a row. A change is applied only if it is not older than what the row holds.",
    "_source_changed_at": "When the source made the latest change to the row.",
    "_bronze_ingested_at": "When that change reached bronze.",
    "_silver_updated_at": "When the silver build last wrote the row.",
}


# --------------------------------------------------------------------------
# Turning bronze rows into change records: data columns plus _is_deleted,
# _seq, _tiebreak, _changed_at and _ingested_at.
# --------------------------------------------------------------------------

def batch_changes(table: Table, bronze: DataFrame) -> tuple[DataFrame, list[str]]:
    data_columns = [c for c in bronze.columns if not c.startswith("_")]
    changed_at = F.col(table.watermark_column) if table.watermark_column else F.col("_ingested_at")
    changes = bronze.select(
        *data_columns,
        (F.col("_op") == "delete").alias("_is_deleted"),
        F.unix_micros(changed_at.cast("timestamp")).alias("_seq"),
        F.unix_micros("_ingested_at").alias("_tiebreak"),
        changed_at.cast("timestamp").alias("_changed_at"),
        "_ingested_at",
    )
    return changes, data_columns


def from_debezium(value: Column, data_type: DataType) -> Column:
    """Convert a field of a Debezium JSON event, read as text, to its column type.

    Relies on the connector settings in ingestion/connector.py: decimals as
    strings, and date/time types in Kafka Connect's encoding (timestamps as
    epoch milliseconds, dates as epoch days). timestamptz arrives as ISO-8601.
    The snapshot rows written by ingest_cdc.py hold dates and timestamps as
    ISO-8601 text, which the same conversions accept.
    """
    is_integer = value.rlike(r"^-?\d+$")
    if isinstance(data_type, (TimestampType, TimestampNTZType)):
        converted = F.when(is_integer, F.timestamp_millis(value.cast("long"))).otherwise(value.cast("timestamp"))
        return converted.cast(data_type)
    if isinstance(data_type, DateType):
        return F.when(is_integer, F.date_from_unix_date(value.cast("int"))).otherwise(value.cast("date"))
    if isinstance(data_type, BinaryType):
        return F.unbase64(value)
    if isinstance(data_type, (NumericType, DecimalType, BooleanType, StringType)):
        return value.cast(data_type)
    # Arrays, structs and anything else stay as the JSON text Debezium sent.
    return value


def cdc_changes(spark: SparkSession, source: Source, table: Table, bronze: DataFrame) -> tuple[DataFrame, list[str]]:
    # Change events are JSON and carry no types, so take them from the source table.
    schema = source.read(spark, f"SELECT * FROM {table.source_relation} WHERE FALSE").schema
    # A delete event only has the row's "before" image.
    image = F.when(F.col("op") == "d", F.col("before")).otherwise(F.col("after"))
    # Parse each row image once, with every field as text, then convert field by field.
    as_text = F.from_json(image, StructType([StructField(field.name, StringType()) for field in schema.fields]))
    fields = [from_debezium(as_text[field.name], field.dataType).alias(field.name) for field in schema.fields]
    changes = bronze.where(F.col("op").isin("c", "u", "d", "r")).select(
        *fields,
        (F.col("op") == "d").alias("_is_deleted"),
        F.col("lsn").alias("_seq"),
        F.col("kafka_offset").alias("_tiebreak"),
        F.col("source_ts").alias("_changed_at"),
        "_ingested_at",
    )
    return changes, schema.fieldNames()


def latest_per_key(table: Table, changes: DataFrame, data_columns: list[str]) -> DataFrame:
    """Collapse the changes to one row per key.

    Data columns come from the newest change that is not a delete, so a deleted
    row keeps its last known values. _has_image is false when the only changes
    seen for a key were deletes.
    """
    keys = list(table.primary_key)
    value_columns = [c for c in data_columns if c not in keys]
    order = F.struct("_seq", "_tiebreak")
    live = ~F.col("_is_deleted")

    aggregates = [
        F.max(F.when(live, F.lit(1))).isNotNull().alias("_has_image"),
        F.max_by("_is_deleted", order).alias("_is_deleted"),
        F.max("_seq").alias("_source_seq"),
        F.max_by("_changed_at", order).alias("_source_changed_at"),
        F.max("_ingested_at").alias("_bronze_ingested_at"),
    ]
    if value_columns:
        # max_by skips rows whose ordering value is null, which leaves out deletes.
        aggregates.append(F.max_by(F.struct(*value_columns), F.when(live, order)).alias("_image"))
    collapsed = changes.groupBy(*keys).agg(*aggregates)

    return collapsed.select(
        *keys,
        *[F.col(f"_image.{c}").alias(c) for c in value_columns],
        "_is_deleted",
        "_source_seq",
        "_source_changed_at",
        "_bronze_ingested_at",
        F.current_timestamp().alias("_silver_updated_at"),
        "_has_image",
    )


# --------------------------------------------------------------------------
# Writing silver
# --------------------------------------------------------------------------

def read_property(spark: SparkSession, table: str, key: str) -> str | None:
    rows = spark.sql(f"SHOW TBLPROPERTIES {table}").where(F.col("key") == key).collect()
    return rows[0]["value"] if rows else None


def new_bronze_rows(spark: SparkSession, bronze: str, silver: str, head: int, incremental: bool) -> DataFrame:
    """The bronze rows silver has not read yet, up to snapshot `head`."""
    if not incremental:
        return spark.sql(f"SELECT * FROM {bronze} VERSION AS OF {head}")

    done = read_property(spark, silver, SNAPSHOT_PROPERTY)
    if done and spark.sql(f"SELECT 1 FROM {bronze}.snapshots WHERE snapshot_id = {done}").first():
        # Exactly what was appended after the snapshot read last time.
        # The reader takes a path or a full table name, so the catalog goes in front.
        catalog = spark.conf.get("spark.sql.defaultCatalog")
        return (
            spark.read.format("iceberg")
            .option("start-snapshot-id", done)
            .option("end-snapshot-id", head)
            .load(f"{catalog}.{bronze}")
        )

    # That snapshot has been expired, or silver predates this bookkeeping.
    # Take everything from shortly before the newest row read so far.
    rows = spark.sql(f"SELECT * FROM {bronze} VERSION AS OF {head}")
    watermark = read_property(spark, silver, WATERMARK_PROPERTY)
    if watermark:
        log.info("%s: the bronze snapshot it last read is not available, reading by time from %s", silver, watermark)
        rows = rows.where(
            F.col("_ingested_at") > F.expr(f"TIMESTAMP '{watermark}' - INTERVAL {LOOKBACK_MINUTES} MINUTES")
        )
    return rows


def add_missing_columns(spark: SparkSession, silver: str, updates: DataFrame) -> None:
    """A column added at the source appears in the updates before it exists in silver."""
    existing = set(spark.table(silver).columns)
    missing = [f for f in updates.schema.fields if f.name not in existing and f.name != "_has_image"]
    if missing:
        definitions = ", ".join(f"`{f.name}` {f.dataType.simpleString()}" for f in missing)
        spark.sql(f"ALTER TABLE {silver} ADD COLUMNS ({definitions})")
        log.info("%s: added column(s) %s", silver, [f.name for f in missing])


def merge(spark: SparkSession, table: Table, updates: DataFrame) -> None:
    silver = table.silver
    columns = [c for c in updates.columns if c != "_has_image"]
    add_missing_columns(spark, silver, updates)

    def target(column: str) -> Column:
        return F.col(f"{silver}.`{column}`")

    def source(column: str) -> Column:
        return F.col(f"s.`{column}`")

    same_key = F.lit(True)
    for key in table.primary_key:
        same_key = same_key & (target(key) == source(key))
    # Ignore a change older than what silver holds, e.g. an event delivered twice.
    not_stale = source("_source_seq") >= target("_source_seq")

    (
        updates.alias("s")
        .mergeInto(silver, same_key)
        # Only deletes were seen for this key: flag the row, keep its last values.
        .whenMatched(not_stale & ~source("_has_image")).update({c: source(c) for c in META_COLUMNS})
        .whenMatched(not_stale).update({c: source(c) for c in columns})
        .whenNotMatched(source("_has_image")).insert({c: source(c) for c in columns})
        .merge()
    )


def build(spark: SparkSession, source: Source, table: Table, full_refresh: bool) -> bool:
    """Bring one silver table up to date. Returns whether it changed."""
    bronze_name, silver = table.bronze, table.silver
    if not table_exists(spark, bronze_name):
        log.info("%s: %s does not exist yet, nothing to do", table.name, bronze_name)
        return False

    # The newest commit in bronze. Everything up to it is read; anything a
    # running ingestion commits after this line waits for the next run.
    latest = spark.sql(f"SELECT snapshot_id FROM {bronze_name}.snapshots ORDER BY committed_at DESC LIMIT 1").first()
    if latest is None:
        log.info("%s: %s is empty, nothing to do", table.name, bronze_name)
        return False
    head = latest[0]

    incremental = table_exists(spark, silver) and not full_refresh
    if incremental and read_property(spark, silver, SNAPSHOT_PROPERTY) == str(head):
        log.info("%s: no new bronze rows", table.name)
        return False

    bronze = new_bronze_rows(spark, bronze_name, silver, head, incremental)
    newest = bronze.agg(F.date_format(F.max("_ingested_at"), "yyyy-MM-dd HH:mm:ss.SSSSSS")).first()[0]
    if newest is None:
        # Bronze changed without gaining rows: its files were compacted.
        spark.sql(f"ALTER TABLE {silver} SET TBLPROPERTIES ('{SNAPSHOT_PROPERTY}' = '{head}')")
        log.info("%s: no new bronze rows", table.name)
        return False

    if table.method == "cdc":
        changes, data_columns = cdc_changes(spark, source, table, bronze)
    else:
        changes, data_columns = batch_changes(table, bronze)
    updates = latest_per_key(table, changes, data_columns)

    if not incremental:
        # The first build, or a full refresh: possibly millions of rows, written
        # in one pass. Nothing is cached, and the row count comes from what
        # Iceberg committed.
        summary, columns = source_descriptions(spark, source, table)
        writer = (
            with_descriptions(updates.where("_has_image").drop("_has_image"), {**columns, **META_DESCRIPTIONS})
            .writeTo(silver)
            .using("iceberg")
            .tableProperty("format-version", "2")
            .tableProperty(
                "comment",
                f"Current state of the source table {table.schema}.{table.name}: one row per primary key, "
                f"with rows deleted at the source kept and flagged. {summary}".strip(),
            )
        )
        if table.partition is not None:
            # Partitioned, so that a merge rewrites the files of the days it
            # touches and not the whole table. Fanout is switched off so that
            # Spark sorts each task's rows by day and writes one file at a
            # time; with it, a task building a year of days holds hundreds of
            # files open at once and runs out of memory.
            writer = writer.partitionedBy(table.partition).tableProperty("write.spark.fanout.enabled", "false")
        writer.createOrReplace()
        keys = spark.sql(
            f"SELECT summary['total-records'] FROM {silver}.snapshots ORDER BY committed_at DESC LIMIT 1"
        ).first()[0]
        record_progress(spark, silver, head, newest)
        log.info("%s: built from %s key(s) -> %s", table.name, keys, silver)
        return True

    # A routine run: the changes since last time, small enough to keep in
    # memory while they are counted and merged.
    updates = updates.persist()
    try:
        keys = updates.count()
        merge(spark, table, updates)
        record_progress(spark, silver, head, newest)
        log.info("%s: merged %d key(s) -> %s", table.name, keys, silver)
        return True
    finally:
        updates.unpersist()


def record_progress(spark: SparkSession, silver: str, head: int, newest: str) -> None:
    """Note how far into bronze the silver table has been built.

    Recorded after the data is written. If the job dies in between, the next
    run reads the same bronze rows again, which changes nothing.
    """
    spark.sql(
        f"ALTER TABLE {silver} SET TBLPROPERTIES "
        f"('{SNAPSHOT_PROPERTY}' = '{head}', '{WATERMARK_PROPERTY}' = '{newest}')"
    )


def record_refresh(source: str, method: str, changed: bool, complete: bool) -> None:
    """Note that silver changed, and that every table of the method was read."""
    path = REFRESH_STATE / f"silver_{source}_{method}.json"
    state = json.loads(path.read_text()) if path.exists() else {}
    now = datetime.now(timezone.utc).isoformat()
    if changed:
        state["changed_at"] = now
    if complete:
        state["loaded_at"] = now
    path.parent.mkdir(parents=True, exist_ok=True)
    draft = path.with_suffix(".json.tmp")
    draft.write_text(json.dumps(state))
    draft.replace(path)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", required=True)
    parser.add_argument("--method", choices=["batch", "cdc", "all"], default="all")
    parser.add_argument("--tables", help="comma-separated; default is every table of the chosen method")
    parser.add_argument("--full-refresh", action="store_true", help="rebuild silver from all of bronze")
    args = parser.parse_args()

    source = load_source(args.source)
    tables = source.select(args.method, args.tables.split(",") if args.tables else None)

    spark = SparkSession.builder.appName(f"build_silver:{source.name}:{args.method}").getOrCreate()
    changed: set[str] = set()

    def work(table: Table) -> None:
        if build(spark, source, table, args.full_refresh):
            changed.add(table.method)

    complete = False
    try:
        run_per_table(log, tables, work)
        complete = not args.tables
    finally:
        # Also after a failure: the tables that did change will not change
        # again when the job is retried.
        for method in {table.method for table in tables}:
            record_refresh(source.name, method, method in changed, complete)
        spark.stop()


if __name__ == "__main__":
    main()
