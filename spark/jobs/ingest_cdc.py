"""CDC ingestion: Kafka (Debezium change events) -> bronze.

One Structured Streaming query per cdc table appends the raw change events to
bronze.<source>_<table>_cdc. The job reads everything that has arrived since
its last run and then stops, so it is run on a schedule rather than left
running. Progress is kept in a checkpoint; a table is never read twice.

The "before" and "after" row images are stored as the JSON text Debezium sent.
build_silver.py applies types and works out the current state.

The first run of a table also loads the rows that already exist. Debezium is
set up to capture changes only, because pushing millions of existing rows
through Kafka one event at a time is slow. Instead this job reads them
straight from the source database, in parallel, and writes them to bronze as
snapshot events (op = r) that sort before every captured change. The
connector must exist before that read, so that no change in between is
lost; the DAG and the Makefile both register it first.

Usage:  spark-submit ingest_cdc.py --source marketplace [--tables orders,payments]
"""

from __future__ import annotations

import argparse
import os
import re

from pyspark.sql import SparkSession
from pyspark.sql import functions as F
from pyspark.sql.streaming import StreamingQuery

from common import Source, Table, get_logger, load_source

log = get_logger("ingest_cdc")

CHECKPOINT_ROOT = os.environ.get("CDC_CHECKPOINT_ROOT", "/opt/platform/state/checkpoints/cdc")
# Upper bound on one micro-batch, so a large backlog is written in several commits.
MAX_OFFSETS_PER_BATCH = 200_000
# Set on the bronze table once its existing rows are loaded.
SNAPSHOT_PROPERTY = "edp.snapshot-loaded"
# Row images are written the way build_silver.py reads Debezium's: timestamps
# in ISO-8601 with microseconds.
JSON_OPTIONS = {"timestampFormat": "yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXX"}


def create_bronze(spark: SparkSession, table: Table) -> None:
    target = table.bronze
    spark.sql(f"""
        CREATE TABLE IF NOT EXISTS {target} (
          op              STRING    COMMENT 'c = insert, u = update, d = delete, r = row read by the initial snapshot',
          lsn             BIGINT    COMMENT 'Position of the change in the source write-ahead log',
          tx_id           BIGINT    COMMENT 'Source transaction id',
          source_ts       TIMESTAMP COMMENT 'When the source committed the change',
          key             STRING    COMMENT 'Primary key of the row, as JSON',
          before          STRING    COMMENT 'Row before the change, as JSON',
          after           STRING    COMMENT 'Row after the change, as JSON',
          kafka_partition INT,
          kafka_offset    BIGINT,
          kafka_timestamp TIMESTAMP,
          _ingested_at    TIMESTAMP COMMENT 'When the event was written to bronze'
        )
        USING iceberg
        PARTITIONED BY (days(_ingested_at))
        -- Every write lands in one day, so shuffling rows by partition first
        -- would only funnel them through a single task.
        TBLPROPERTIES (
          'format-version' = '2',
          'write.distribution-mode' = 'none',
          'comment' = 'Change events of the source table {table.schema}.{table.name}: every insert, update and delete as Debezium captured it, and one snapshot event (op = r) per row that existed before capture began. Rows are only ever added.'
        )
    """)


def load_snapshot(spark: SparkSession, source: Source, table: Table) -> None:
    """Write the rows the table holds now to bronze, once.

    They get lsn 0 and offset -1, below any real event, so a change captured
    for the same row always wins, whichever of the two was read first.
    """
    target = table.bronze
    properties = spark.sql(f"SHOW TBLPROPERTIES {target}").where(F.col("key") == SNAPSHOT_PROPERTY)
    if not properties.isEmpty():
        return

    rows = source.read_table(spark, table)
    now = F.current_timestamp()
    snapshot = rows.select(
        F.lit("r").alias("op"),
        F.lit(0).cast("long").alias("lsn"),
        F.lit(None).cast("long").alias("tx_id"),
        now.alias("source_ts"),
        F.to_json(F.struct(*table.primary_key)).alias("key"),
        F.lit(None).cast("string").alias("before"),
        F.to_json(F.struct(*rows.columns), JSON_OPTIONS).alias("after"),
        F.lit(-1).alias("kafka_partition"),
        F.lit(-1).cast("long").alias("kafka_offset"),
        now.alias("kafka_timestamp"),
        now.alias("_ingested_at"),
    )
    snapshot.writeTo(target).option("fanout-enabled", "true").append()
    # Set after the rows are committed. If the job dies in between, the next
    # run loads them again, and the silver build keeps one row per key.
    spark.sql(f"ALTER TABLE {target} SET TBLPROPERTIES ('{SNAPSHOT_PROPERTY}' = 'true')")
    count = spark.sql(
        f"SELECT summary['added-records'] FROM {target}.snapshots ORDER BY committed_at DESC LIMIT 1"
    ).first()[0]
    log.info("%s: loaded %s existing row(s) -> %s", table.name, count, target)


def start_query(spark: SparkSession, table: Table, bootstrap_servers: str) -> StreamingQuery:
    target = table.bronze
    value = F.col("value").cast("string")
    events = (
        spark.readStream.format("kafka")
        .option("kafka.bootstrap.servers", bootstrap_servers)
        # By pattern, not by name: Debezium creates a table's topic with its first
        # change, and until then there is simply nothing to read.
        .option("subscribePattern", re.escape(table.topic))
        .option("startingOffsets", "earliest")
        .option("maxOffsetsPerTrigger", MAX_OFFSETS_PER_BATCH)
        .load()
        .where(F.col("value").isNotNull())
        .select(
            F.get_json_object(value, "$.op").alias("op"),
            F.get_json_object(value, "$.source.lsn").cast("long").alias("lsn"),
            F.get_json_object(value, "$.source.txId").cast("long").alias("tx_id"),
            F.timestamp_millis(F.get_json_object(value, "$.source.ts_ms").cast("long")).alias("source_ts"),
            F.col("key").cast("string").alias("key"),
            F.get_json_object(value, "$.before").alias("before"),
            F.get_json_object(value, "$.after").alias("after"),
            F.col("partition").alias("kafka_partition"),
            F.col("offset").alias("kafka_offset"),
            F.col("timestamp").alias("kafka_timestamp"),
            F.current_timestamp().alias("_ingested_at"),
        )
    )
    return (
        events.writeStream.format("iceberg")
        .outputMode("append")
        .queryName(f"cdc_{table.source}_{table.name}")
        .trigger(availableNow=True)
        .option("checkpointLocation", f"{CHECKPOINT_ROOT}/{table.source}/{table.name}")
        .option("fanout-enabled", "true")
        .toTable(target)
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", required=True)
    parser.add_argument("--tables", help="comma-separated; default is every cdc table of the source")
    args = parser.parse_args()

    source = load_source(args.source)
    tables = source.select("cdc", args.tables.split(",") if args.tables else None)
    bootstrap_servers = os.environ["KAFKA_BOOTSTRAP_SERVERS"]

    spark = SparkSession.builder.appName(f"ingest_cdc:{source.name}").getOrCreate()
    failed = []
    try:
        for table in tables:
            create_bronze(spark, table)
            try:
                load_snapshot(spark, source, table)
            except Exception:
                log.exception("%s: loading the existing rows failed", table.name)
                failed.append(table.name)
        # A table whose snapshot failed is left alone until the next run.
        tables = [table for table in tables if table.name not in failed]
        queries = {table.name: start_query(spark, table, bootstrap_servers) for table in tables}
        for name, query in queries.items():
            try:
                query.awaitTermination()
                events = sum(progress["numInputRows"] for progress in query.recentProgress)
                log.info("%s: %d change event(s) -> bronze.%s_%s_cdc", name, events, source.name, name)
            except Exception:
                log.exception("%s failed", name)
                failed.append(name)
    finally:
        spark.stop()
    if failed:
        raise SystemExit(f"Failed tables: {', '.join(failed)}")


if __name__ == "__main__":
    main()
