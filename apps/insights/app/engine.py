"""The API's connection to the engine, ClickHouse over HTTP, and a query
function that times what it runs."""

import asyncio
import logging
import time
from contextvars import ContextVar
from dataclasses import dataclass

import clickhouse_connect
from clickhouse_connect.driver.asyncclient import AsyncClient
from clickhouse_connect.driver.exceptions import ClickHouseError

from app.config import Settings
from app.queries import Statement

logger = logging.getLogger("insights.engine")


@dataclass
class RequestTiming:
    """What one HTTP request spent in the engine."""

    engine_seconds: float = 0.0
    queries: int = 0


# Set by the timing middleware for the request being handled; fetch() adds to it.
request_timing: ContextVar[RequestTiming | None] = ContextVar("request_timing", default=None)


class EngineUnavailable(Exception):
    """The engine could not be reached or did not answer the query."""


async def connect(settings: Settings, connections: int) -> AsyncClient:
    """A client that keeps up to `connections` connections open. The load test's
    sql mode opens its own here, so it talks to the engine as the API does."""
    return await clickhouse_connect.get_async_client(
        host=settings.engine_host,
        port=settings.engine_port,
        username=settings.engine_user,
        password=settings.engine_password,
        connector_limit=connections,
        connector_limit_per_host=connections,
        connect_timeout=5,
        # The engine gives up on a query first and says so; this is for an
        # engine that has stopped answering at all.
        send_receive_timeout=settings.query_timeout_seconds + 5,
        settings={"max_execution_time": settings.query_timeout_seconds},
        # Queries that run at the same time cannot share a session.
        autogenerate_session_id=False,
        # The answers are small and the engine is near.
        compress=False,
    )


class Engine:
    def __init__(self, settings: Settings):
        self._settings = settings
        self._client: AsyncClient | None = None
        self._connecting = asyncio.Lock()
        self._free = asyncio.Semaphore(settings.pool_size)

    async def _connected(self) -> AsyncClient:
        # Not at start-up but with the first query: the API starts even while
        # the engine is still starting, and /healthz says when it can be reached.
        async with self._connecting:
            if self._client is None:
                self._client = await connect(self._settings, self._settings.pool_size)
            return self._client

    async def stop(self) -> None:
        if self._client is not None:
            await self._client.close()

    async def fetch(self, statement: Statement) -> list[dict]:
        """Runs one statement and returns its rows.

        The time recorded is from sending the statement to having read the
        whole result. Waiting for a free connection is not in it; that wait
        shows up in the request's total time instead.
        """
        async with self._free:
            try:
                client = self._client or await self._connected()
                started = time.perf_counter()
                result = await client.query(statement.sql, statement.params)
                rows = list(result.named_results())
                elapsed = time.perf_counter() - started
            except (ClickHouseError, OSError, asyncio.TimeoutError) as error:
                logger.exception("query failed")
                raise EngineUnavailable("the engine did not answer the query") from error

        timing = request_timing.get()
        if timing is not None:
            timing.engine_seconds += elapsed
            timing.queries += 1
        return rows
