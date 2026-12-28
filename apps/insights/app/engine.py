"""The API's connection to the engine: a pool of MySQL-protocol connections
and a query function that times what it runs."""

import asyncio
import logging
import time
from contextvars import ContextVar
from dataclasses import dataclass

import asyncmy
from asyncmy.cursors import DictCursor
from asyncmy.errors import Error as DriverError

from app.config import Settings
from app.queries import Statement

logger = logging.getLogger("insights.engine")

# A connection that has sat unused for this long is replaced rather than
# reused, so the pool does not hold on to connections the engine or a
# firewall has already dropped.
_RECYCLE_SECONDS = 1800


@dataclass
class RequestTiming:
    """What one HTTP request spent in the engine."""

    engine_seconds: float = 0.0
    queries: int = 0


# Set by the timing middleware for the request being handled; fetch() adds to it.
request_timing: ContextVar[RequestTiming | None] = ContextVar("request_timing", default=None)


class EngineUnavailable(Exception):
    """The engine could not be reached or did not answer the query."""


def connection_options(settings: Settings) -> dict:
    """How every connection to the engine is opened. The load test's sql mode
    uses the same options, so it talks to the engine as the API does."""
    return {
        "host": settings.engine_host,
        "port": settings.engine_port,
        "user": settings.engine_user,
        "password": settings.engine_password,
        "autocommit": True,
        "connect_timeout": 5,
        # Planning has a limit of its own (three seconds unless set): it reads
        # the table's metadata, which is slow when a pipeline keeps the machine busy.
        "init_command": f"SET query_timeout = {settings.query_timeout_seconds}, "
                        f"new_planner_optimize_timeout = {settings.planning_timeout_seconds * 1000}",
        # The engine gives up on a query first and says so; the read timeout
        # is for an engine that has stopped answering at all.
        "read_timeout": settings.query_timeout_seconds + 5,
    }


class Engine:
    def __init__(self, settings: Settings):
        self._settings = settings
        self._pool = None

    async def start(self) -> None:
        self._pool = await asyncmy.create_pool(
            # No connection is opened here: the API starts even while the
            # engine is still starting, and /healthz says when it can be reached.
            minsize=0,
            maxsize=self._settings.pool_size,
            pool_recycle=_RECYCLE_SECONDS,
            **connection_options(self._settings),
        )

    async def stop(self) -> None:
        self._pool.close()
        await self._pool.wait_closed()

    async def fetch(self, statement: Statement) -> list[dict]:
        """Runs one statement and returns its rows.

        The time recorded is from sending the statement to having read the
        whole result. Waiting for a free connection is not in it; that wait
        shows up in the request's total time instead.
        """
        try:
            connection = await self._pool.acquire()
        except (DriverError, OSError, asyncio.TimeoutError) as error:
            raise EngineUnavailable("could not connect to the engine") from error
        reusable = False
        try:
            started = time.perf_counter()
            async with connection.cursor(DictCursor) as cursor:
                await cursor.execute(statement.sql, statement.params)
                rows = await cursor.fetchall()
            elapsed = time.perf_counter() - started
            reusable = True
        except (DriverError, OSError, asyncio.TimeoutError) as error:
            logger.exception("query failed")
            raise EngineUnavailable("the engine did not answer the query") from error
        finally:
            # After any failure, a cancelled request included, the connection
            # may still have a half-read answer on it. It is closed, not put
            # back, so the next request cannot read that answer as its own.
            if not reusable:
                connection.close()
            self._pool.release(connection)

        timing = request_timing.get()
        if timing is not None:
            timing.engine_seconds += elapsed
            timing.queries += 1
        return rows
