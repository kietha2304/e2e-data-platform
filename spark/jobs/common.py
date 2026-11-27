"""Shared helpers for the platform's Spark jobs: config loading and table I/O."""

from __future__ import annotations

import logging
import math
import os
import re
import sys
from dataclasses import dataclass

import yaml
from pyspark.sql import Column, DataFrame, SparkSession
from pyspark.sql.functions import partitioning

CONFIG_PATH = os.environ.get("INGESTION_CONFIG", "/opt/platform/ingestion/sources.yml")

METHODS = ("batch", "cdc")
# partition_by in the config: a transform and a column, e.g. days(created_at).
PARTITION_SPEC = re.compile(r"(days|months)\((\w+)\)")
# A source table larger than this is read in several id ranges at once.
ROWS_PER_READ = 250_000
MAX_PARALLEL_READS = 32


def get_logger(name: str) -> logging.Logger:
    logging.basicConfig(
        stream=sys.stdout,
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    return logging.getLogger(name)


@dataclass(frozen=True)
class Table:
    source: str
    name: str
    schema: str
    primary_key: tuple[str, ...]
    method: str
    watermark_column: str | None
    topic_prefix: str
    partition_by: str | None = None

    @property
    def source_relation(self) -> str:
        return f'"{self.schema}"."{self.name}"'

    @property
    def bronze(self) -> str:
        suffix = "_cdc" if self.method == "cdc" else ""
        return f"bronze.{self.source}_{self.name}{suffix}"

    @property
    def silver(self) -> str:
        return f"silver.{self.source}_{self.name}"

    @property
    def topic(self) -> str:
        return f"{self.topic_prefix}.{self.schema}.{self.name}"

    @property
    def partition(self) -> Column | None:
        """How the silver table is partitioned, or None for a small table."""
        if not self.partition_by:
            return None
        transform, column = PARTITION_SPEC.fullmatch(self.partition_by).groups()
        return getattr(partitioning, transform)(column)


@dataclass(frozen=True)
class Source:
    name: str
    jdbc_url: str
    user: str
    password: str
    schema: str
    topic_prefix: str
    tables: tuple[Table, ...]

    def select(self, method: str | None = None, names: list[str] | None = None) -> list[Table]:
        """Tables of this source, optionally narrowed by method and by name."""
        tables = [t for t in self.tables if method in (None, "all", t.method)]
        if names:
            unknown = set(names) - {t.name for t in tables}
            if unknown:
                raise ValueError(f"Not {method or 'configured'} tables of source {self.name}: {sorted(unknown)}")
            tables = [t for t in tables if t.name in names]
        return tables

    def read(self, spark: SparkSession, query: str) -> DataFrame:
        """Run a query on the source database and return the result."""
        return (
            spark.read.format("jdbc")
            .option("url", self.jdbc_url)
            .option("user", self.user)
            .option("password", self.password)
            .option("driver", "org.postgresql.Driver")
            .option("fetchsize", 10000)
            .option("query", query)
            .load()
        )

    def read_table(self, spark: SparkSession, table: Table, where: str = "") -> DataFrame:
        """Read a source table, or the rows of it that match `where`.

        A large read is split into ranges of the primary key that are fetched
        side by side, which is what makes a first load of millions of rows quick.
        That needs a single numeric key; any other table is read in one go.
        """
        query = f"SELECT * FROM {table.source_relation} {where}"
        if len(table.primary_key) != 1:
            return self.read(spark, query)
        key = table.primary_key[0]
        low, high, rows = self.read(
            spark, f'SELECT MIN("{key}"), MAX("{key}"), COUNT(*) FROM {table.source_relation} {where}'
        ).first()
        if rows <= ROWS_PER_READ or not isinstance(low, int):
            return self.read(spark, query)
        return (
            spark.read.format("jdbc")
            .option("url", self.jdbc_url)
            .option("user", self.user)
            .option("password", self.password)
            .option("driver", "org.postgresql.Driver")
            .option("fetchsize", 10000)
            .option("dbtable", f"({query}) AS source_rows")
            .option("partitionColumn", key)
            .option("lowerBound", low)
            .option("upperBound", high + 1)
            .option("numPartitions", min(MAX_PARALLEL_READS, math.ceil(rows / ROWS_PER_READ)))
            .load()
        )


def _env(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        raise RuntimeError(f"Environment variable {name} is not set")
    return value


def load_source(name: str, path: str = CONFIG_PATH, connect: bool = True) -> Source:
    """Read one source from the ingestion config.

    With connect=False the connection settings are left empty, for callers
    that only need the table list.
    """
    with open(path) as f:
        config = yaml.safe_load(f)
    try:
        raw = config["sources"][name]
    except KeyError:
        raise ValueError(f"Source {name!r} is not defined in {path}") from None

    schema = raw.get("schema", "public")
    topic_prefix = raw.get("topic_prefix", name)
    tables = []
    for table_name, spec in raw["tables"].items():
        method = spec.get("method", "batch")
        watermark = spec.get("watermark_column")
        primary_key = tuple(spec.get("primary_key") or ())
        if method not in METHODS:
            raise ValueError(f"{name}.{table_name}: method must be one of {METHODS}, got {method!r}")
        if not primary_key:
            raise ValueError(f"{name}.{table_name}: primary_key is required")
        if method == "cdc" and watermark:
            raise ValueError(f"{name}.{table_name}: watermark_column applies to batch tables only")
        partition_by = spec.get("partition_by")
        if partition_by and not PARTITION_SPEC.fullmatch(partition_by):
            raise ValueError(f"{name}.{table_name}: partition_by must be days(<column>) or months(<column>)")
        tables.append(Table(name, table_name, schema, primary_key, method, watermark, topic_prefix, partition_by))

    return Source(
        name=name,
        jdbc_url=_env(raw["jdbc_url_env"]) if connect else "",
        user=_env(raw["user_env"]) if connect else "",
        password=_env(raw["password_env"]) if connect else "",
        schema=schema,
        topic_prefix=topic_prefix,
        tables=tuple(tables),
    )


def source_descriptions(spark: SparkSession, source: Source, table: Table) -> tuple[str, dict[str, str]]:
    """What the source database says a table and its columns mean.

    Taken from the COMMENTs on the source table. The lakehouse copies carry
    them along, so the definitions show up in SQL clients and in DataHub.
    """
    rows = source.read(
        spark,
        "SELECT a.attname AS name, COL_DESCRIPTION(a.attrelid, a.attnum) AS description, "
        "OBJ_DESCRIPTION(a.attrelid) AS table_description "
        f"FROM pg_attribute AS a WHERE a.attrelid = '{table.source_relation}'::REGCLASS "
        "AND a.attnum > 0 AND NOT a.attisdropped",
    ).collect()
    table_description = next((row["table_description"] for row in rows if row["table_description"]), "")
    return table_description, {row["name"]: row["description"] for row in rows if row["description"]}


def with_descriptions(rows: DataFrame, descriptions: dict[str, str]) -> DataFrame:
    """Attach column descriptions; a table created from the result keeps them."""
    for column, description in descriptions.items():
        if column in rows.columns:
            rows = rows.withMetadata(column, {"comment": description})
    return rows


def table_exists(spark: SparkSession, name: str) -> bool:
    return spark.catalog.tableExists(name)


def run_per_table(log: logging.Logger, tables: list[Table], work) -> None:
    """Call work(table) for each table. One failure does not stop the rest;
    the job fails at the end if any table failed."""
    failed = []
    for table in tables:
        try:
            work(table)
        except Exception:
            log.exception("%s.%s failed", table.source, table.name)
            failed.append(table.name)
    if failed:
        raise SystemExit(f"Failed tables: {', '.join(failed)}")
