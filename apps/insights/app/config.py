"""The app's configuration, read from environment variables.

The API and the load test both use it, so they always talk to the same engine
and the same tables.
"""

import os
import re
from dataclasses import dataclass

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


def load_settings() -> Settings:
    tables = os.environ.get("INSIGHTS_TABLES", "lakehouse.serving")
    # The location is the one piece of configuration that is written into the
    # SQL text, so it must be nothing but names.
    if not _LOCATION.fullmatch(tables):
        raise ValueError(f"INSIGHTS_TABLES must be plain names separated by dots, not {tables!r}")
    pool_size = int(os.environ.get("INSIGHTS_POOL_SIZE", "10"))
    if pool_size < 1:
        raise ValueError("INSIGHTS_POOL_SIZE must be at least 1")
    return Settings(
        engine_host=os.environ.get("INSIGHTS_ENGINE_HOST", "starrocks"),
        engine_port=int(os.environ.get("INSIGHTS_ENGINE_PORT", "9030")),
        engine_user=os.environ.get("INSIGHTS_ENGINE_USER", "app"),
        engine_password=os.environ.get("INSIGHTS_ENGINE_PASSWORD", ""),
        tables=tables,
        pool_size=pool_size,
        query_timeout_seconds=int(os.environ.get("INSIGHTS_QUERY_TIMEOUT_SECONDS", "15")),
    )
