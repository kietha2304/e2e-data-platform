"""The app's configuration, read from environment variables.

The API and the load test both use it, so they always talk to the same engine
and the same tables.
"""

import os
import re
from dataclasses import dataclass, replace

# Where the tables are: one to three plain names with dots between them, for
# example lakehouse.serving (catalog and namespace) or insights_dev (a
# database in StarRocks's own catalog).
_LOCATION = re.compile(r"[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*){0,2}")


@dataclass(frozen=True)
class Settings:
    engine_host: str
    engine_port: int
    engine_user: str
    engine_password: str
    tables: str
    pool_size: int
    query_timeout_seconds: int
    planning_timeout_seconds: int


def _location(variable: str, default: str) -> str:
    # The location is the one piece of configuration that is written into the
    # SQL text, so it must be nothing but names.
    tables = os.environ.get(variable, default)
    if not _LOCATION.fullmatch(tables):
        raise ValueError(f"{variable} must be plain names separated by dots, not {tables!r}")
    return tables


def _pool_size(variable: str, default: str) -> int:
    pool_size = int(os.environ.get(variable, default))
    if pool_size < 1:
        raise ValueError(f"{variable} must be at least 1")
    return pool_size


def load_settings() -> Settings:
    """For the seller and buyer pages, and the load test."""
    return Settings(
        engine_host=os.environ.get("INSIGHTS_ENGINE_HOST", "starrocks"),
        engine_port=int(os.environ.get("INSIGHTS_ENGINE_PORT", "9030")),
        engine_user=os.environ.get("INSIGHTS_ENGINE_USER", "insights_external"),
        engine_password=os.environ.get("INSIGHTS_ENGINE_PASSWORD", ""),
        tables=_location("INSIGHTS_TABLES", "lakehouse.serving"),
        pool_size=_pool_size("INSIGHTS_POOL_SIZE", "10"),
        query_timeout_seconds=int(os.environ.get("INSIGHTS_QUERY_TIMEOUT_SECONDS", "15")),
        planning_timeout_seconds=int(os.environ.get("INSIGHTS_PLANNING_TIMEOUT_SECONDS", "3")),
    )


def load_internal_settings() -> Settings:
    """For the internal page: the same engine, with a user and tables of its own."""
    return replace(
        load_settings(),
        engine_user=os.environ.get("INSIGHTS_INTERNAL_ENGINE_USER", "insights_internal"),
        engine_password=os.environ.get("INSIGHTS_INTERNAL_ENGINE_PASSWORD", ""),
        tables=_location("INSIGHTS_INTERNAL_TABLES", "lakehouse.marts"),
        pool_size=_pool_size("INSIGHTS_INTERNAL_POOL_SIZE", "3"),
        # The marts have no cache warmed for them, so planning may take longer
        # than the three seconds StarRocks allows by itself.
        planning_timeout_seconds=int(os.environ.get("INSIGHTS_INTERNAL_PLANNING_TIMEOUT_SECONDS", "10")),
    )
