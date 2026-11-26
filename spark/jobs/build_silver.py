"""Silver build: bronze -> silver.

Silver holds the current state of each source row: one row per primary key,
typed, with these columns added:

  _is_deleted          true once the row was deleted at the source
  _source_seq          orders changes to a row; a change is applied only if it
                       is not older than what silver already holds
  _source_changed_at   when the source made the change
  _bronze_ingested_at  when the change reached bronze
  _silver_updated_at   when this job last wrote the row

Each run reads the bronze rows that arrived since the previous run and merges
them. How far it got is stored on the silver table as the property
'edp.bronze-watermark'.

Usage:  spark-submit build_silver.py --source shop [--method batch|cdc|all]
                                     [--tables orders,payments] [--full-refresh]
"""

from __future__ import annotations

import argparse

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
    TimestampNTZType,
    TimestampType,
)

from common import Source, Table, get_logger, load_source, run_per_table, table_exists

log = get_logger("build_silver")

WATERMARK_PROPERTY = "edp.bronze-watermark"
# Re-read this much bronze before the watermark, in case a bronze write was
# stamped before the previous run but committed after it. Merging is
# idempotent, so re-reading is safe.
LOOKBACK_MINUTES = 15

META_COLUMNS = ["_is_deleted", "_source_seq", "_source_changed_at", "_bronze_ingested_at", "_silver_updated_at"]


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
    schema = source.read(spark, f"SELECT * FROM {table.source_relation} WHERE false").schema
    # A delete event only has the row's "before" image.
    image = F.when(F.col("op") == "d", F.col("before")).otherwise(F.col("after"))
    fields = [
        from_debezium(F.get_json_object(image, f"$['{field.name}']"), field.dataType).alias(field.name)
        for field in schema.fields
    ]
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

def read_watermark(spark: SparkSession, silver: str) -> str | None:
    rows = spark.sql(f"SHOW TBLPROPERTIES {silver}").where(F.col("key") == WATERMARK_PROPERTY).collect()
    return rows[0]["value"] if rows else None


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


def build(spark: SparkSession, source: Source, table: Table, full_refresh: bool) -> None:
    bronze_name, silver = table.bronze, table.silver
    if not table_exists(spark, bronze_name):
        log.info("%s: %s does not exist yet, nothing to do", table.name, bronze_name)
        return

    silver_exists = table_exists(spark, silver)
    incremental = silver_exists and not full_refresh
    watermark = read_watermark(spark, silver) if incremental else None

    bronze = spark.table(bronze_name)
    if watermark:
        bronze = bronze.where(
            F.col("_ingested_at") > F.expr(f"TIMESTAMP '{watermark}' - INTERVAL {LOOKBACK_MINUTES} MINUTES")
        )

    newest = bronze.agg(F.date_format(F.max("_ingested_at"), "yyyy-MM-dd HH:mm:ss.SSSSSS")).first()[0]
    if newest is None or newest == watermark:
        log.info("%s: no new bronze rows", table.name)
        return

    if table.method == "cdc":
        changes, data_columns = cdc_changes(spark, source, table, bronze)
    else:
        changes, data_columns = batch_changes(table, bronze)
    updates = latest_per_key(table, changes, data_columns).persist()

    try:
        keys = updates.count()
        if incremental:
            merge(spark, table, updates)
        else:
            (
                updates.where("_has_image").drop("_has_image")
                .writeTo(silver)
                .using("iceberg")
                .tableProperty("format-version", "2")
                .createOrReplace()
            )
        # Recorded after the data is written. If the job dies in between, the
        # next run merges the same rows again, which changes nothing.
        spark.sql(f"ALTER TABLE {silver} SET TBLPROPERTIES ('{WATERMARK_PROPERTY}' = '{newest}')")
        log.info("%s: %s %d key(s) -> %s", table.name, "merged" if incremental else "built from", keys, silver)
    finally:
        updates.unpersist()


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
    try:
        run_per_table(log, tables, lambda t: build(spark, source, t, args.full_refresh))
    finally:
        spark.stop()


if __name__ == "__main__":
    main()
