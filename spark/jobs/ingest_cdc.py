"""CDC ingestion: Kafka (Debezium change events) -> bronze.

One Structured Streaming query per cdc table appends the raw change events to
bronze.<source>_<table>_cdc. The job reads everything that has arrived since
its last run and then stops, so it is run on a schedule rather than left
running. Progress is kept in a checkpoint; a table is never read twice.

The "before" and "after" row images are stored as the JSON text Debezium sent.
build_silver.py applies types and works out the current state.

Usage:  spark-submit ingest_cdc.py --source shop [--tables orders,payments]
"""

from __future__ import annotations

import argparse
import os

from pyspark.sql import SparkSession
from pyspark.sql import functions as F
from pyspark.sql.streaming import StreamingQuery

from common import Table, get_logger, load_source

log = get_logger("ingest_cdc")

CHECKPOINT_ROOT = os.environ.get("CDC_CHECKPOINT_ROOT", "/opt/platform/state/checkpoints/cdc")
# Upper bound on one micro-batch, so a large backlog is written in several commits.
MAX_OFFSETS_PER_BATCH = 200_000


def start_query(spark: SparkSession, table: Table, bootstrap_servers: str) -> StreamingQuery:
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
        TBLPROPERTIES ('format-version' = '2')
    """)

    value = F.col("value").cast("string")
    events = (
        spark.readStream.format("kafka")
        .option("kafka.bootstrap.servers", bootstrap_servers)
        .option("subscribe", table.topic)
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

    source = load_source(args.source, connect=False)
    tables = source.select("cdc", args.tables.split(",") if args.tables else None)
    bootstrap_servers = os.environ["KAFKA_BOOTSTRAP_SERVERS"]

    spark = SparkSession.builder.appName(f"ingest_cdc:{source.name}").getOrCreate()
    failed = []
    try:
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
