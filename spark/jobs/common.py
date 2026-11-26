"""Shared helpers for the platform's Spark jobs: config loading and table I/O."""

from __future__ import annotations

import logging
import os
import sys
from dataclasses import dataclass

import yaml
from pyspark.sql import DataFrame, SparkSession

CONFIG_PATH = os.environ.get("INGESTION_CONFIG", "/opt/platform/ingestion/sources.yml")

METHODS = ("batch", "cdc")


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
        tables.append(Table(name, table_name, schema, primary_key, method, watermark, topic_prefix))

    return Source(
        name=name,
        jdbc_url=_env(raw["jdbc_url_env"]) if connect else "",
        user=_env(raw["user_env"]) if connect else "",
        password=_env(raw["password_env"]) if connect else "",
        schema=schema,
        topic_prefix=topic_prefix,
        tables=tuple(tables),
    )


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
