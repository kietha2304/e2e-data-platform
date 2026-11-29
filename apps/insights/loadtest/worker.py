"""One process of the load generator.

It runs some of a level's simulated users on one event loop. A user owns its
connection and its result lists and shares nothing with the other users, so
no user ever waits for another inside the tool: when a query is slow, it is
the engine (or the API) that was slow.

A user opens the dashboard of one shop after another without pausing: it
asks the page's questions in order, each as soon as the last one is answered.
"""

import asyncio
import random
import time
from array import array
from dataclasses import dataclass
from datetime import date
from multiprocessing.connection import Connection

import aiohttp
import asyncmy
import uvloop

from app.config import Settings
from app.engine import connection_options
from app.queries import Queries
from loadtest.page import QUESTIONS

# How long a user waits after a failed query before the next one, so that an
# engine that is down is not hammered with reconnects.
_PAUSE_AFTER_ERROR = 0.05
_ERROR_SAMPLES = 3


@dataclass(frozen=True)
class WorkerSpec:
    mode: str
    users: int
    seed: int
    # Each shop with its market's as-of date, which sql mode puts into its statements.
    shops: list[tuple[int, date]]
    # Running totals of the shops' weights, or None to pick uniformly.
    cumulative_weights: list[float] | None
    settings: Settings
    api_url: str
    request_timeout_seconds: float


@dataclass(frozen=True)
class Schedule:
    """When to work, as wall-clock times, the one clock the processes share."""

    warmup_start: float
    measure_start: float
    measure_end: float


class SqlUser:
    """Sends the dashboard's statements straight to the engine."""

    def __init__(self, spec: WorkerSpec):
        self._options = connection_options(spec.settings)
        self._queries = Queries(spec.settings.tables)
        self._connection = None
        self._cursor = None

    async def open(self) -> None:
        self._connection = await asyncmy.connect(**self._options)
        self._cursor = self._connection.cursor()

    async def ask(self, question, shop: int, as_of: date) -> float | None:
        statement = question.statement(self._queries, shop, as_of)
        await self._cursor.execute(statement.sql, statement.params)
        await self._cursor.fetchall()
        return None

    async def close(self) -> None:
        if self._connection is not None:
            self._connection.close()


class HttpUser:
    """Calls the API as the dashboard does, on one kept-alive connection."""

    def __init__(self, spec: WorkerSpec):
        self._api_url = spec.api_url.rstrip("/")
        self._timeout = aiohttp.ClientTimeout(total=spec.request_timeout_seconds)
        self._session = None

    async def open(self) -> None:
        self._session = aiohttp.ClientSession(connector=aiohttp.TCPConnector(limit=1), timeout=self._timeout)
        # One request now, so the connection exists before anything is timed.
        async with self._session.get(self._api_url + "/healthz") as response:
            await response.read()
            if response.status != 200:
                raise RuntimeError(f"{self._api_url}/healthz answered HTTP {response.status}")

    async def ask(self, question, shop: int, as_of: date) -> float | None:
        async with self._session.get(self._api_url + question.path.format(shop=shop)) as response:
            await response.read()
            if response.status != 200:
                raise RuntimeError(f"HTTP {response.status} for {question.name}")
            return _engine_seconds(response.headers.get("Server-Timing", ""))

    async def close(self) -> None:
        if self._session is not None:
            await self._session.close()


def _engine_seconds(server_timing: str) -> float | None:
    """The engine's share of a request, from the API's Server-Timing header
    (engine;dur=4.21, total;dur=5.02)."""
    marker = "engine;dur="
    start = server_timing.find(marker)
    if start < 0:
        return None
    return float(server_timing[start + len(marker):].split(",")[0]) / 1000


class Results:
    """What one user measured: per question, the latencies in microseconds."""

    def __init__(self):
        self.latencies = [array("I") for _ in QUESTIONS]
        self.engine = [array("I") for _ in QUESTIONS]
        self.errors = [0] * len(QUESTIONS)
        self.error_samples: list[str] = []


async def _run_user(user, spec: WorkerSpec, picker: random.Random, measure_start: float, measure_end: float) -> Results:
    """Opens dashboards until the window closes. Times are perf_counter times."""
    results = Results()
    clock = time.perf_counter
    while True:
        if spec.cumulative_weights is None:
            shop, as_of = picker.choice(spec.shops)
        else:
            shop, as_of = picker.choices(spec.shops, cum_weights=spec.cumulative_weights)[0]
        for index, question in enumerate(QUESTIONS):
            # The clock is read immediately before the query is sent and
            # immediately after its whole answer has been read.
            started = clock()
            if started >= measure_end:
                return results
            try:
                engine_seconds = await user.ask(question, shop, as_of)
                finished = clock()
            except Exception as error:
                # Every failure is counted, whatever it is.
                if measure_start <= clock() < measure_end:
                    results.errors[index] += 1
                    if len(results.error_samples) < _ERROR_SAMPLES:
                        results.error_samples.append(f"{question.name}: {type(error).__name__}: {error}"[:200])
                await asyncio.sleep(_PAUSE_AFTER_ERROR)
                await _reopen(user)
                continue
            # A query counts for the window in which it finished. One still
            # running when the window closes is not counted.
            if measure_start <= finished < measure_end:
                results.latencies[index].append(round((finished - started) * 1e6))
                if engine_seconds is not None:
                    results.engine[index].append(round(engine_seconds * 1e6))


async def _reopen(user) -> None:
    """After a failure the connection may be unusable; a new one replaces it."""
    try:
        await user.close()
        await user.open()
    except Exception:
        # Nothing to do here: the next query fails and is counted.
        pass


async def _cpu_share(measure_start: float, measure_end: float) -> float:
    """The share of one core this process used during the window."""
    await asyncio.sleep(max(0.0, measure_start - time.perf_counter()))
    cpu, wall = time.process_time(), time.perf_counter()
    await asyncio.sleep(max(0.0, measure_end - time.perf_counter()))
    return (time.process_time() - cpu) / (time.perf_counter() - wall)


async def _work(spec: WorkerSpec, pipe: Connection) -> None:
    user_type = SqlUser if spec.mode == "sql" else HttpUser
    users = [user_type(spec) for _ in range(spec.users)]
    try:
        # Every connection is open before the parent starts the clock.
        await asyncio.gather(*(user.open() for user in users))
    except Exception as error:
        # Reported to the parent, which stops the run.
        pipe.send(("failed", f"{type(error).__name__}: {error}"))
        return
    pipe.send(("ready", None))

    schedule: Schedule = await asyncio.get_running_loop().run_in_executor(None, pipe.recv)
    # The schedule is in wall-clock time; everything here is timed with the
    # steadier perf_counter, so the schedule is moved onto that clock once.
    shift = time.perf_counter() - time.time()
    measure_start, measure_end = schedule.measure_start + shift, schedule.measure_end + shift
    await asyncio.sleep(max(0.0, schedule.warmup_start + shift - time.perf_counter()))

    pickers = [random.Random(spec.seed * 100_003 + number) for number in range(spec.users)]
    *results, cpu_share = await asyncio.gather(
        *(_run_user(user, spec, picker, measure_start, measure_end) for user, picker in zip(users, pickers)),
        _cpu_share(measure_start, measure_end))
    await asyncio.gather(*(user.close() for user in users), return_exceptions=True)

    def merged(arrays: list[array]) -> bytes:
        return b"".join(each.tobytes() for each in arrays)

    pipe.send(("done", {
        "latencies": [merged([user.latencies[index] for user in results]) for index in range(len(QUESTIONS))],
        "engine": [merged([user.engine[index] for user in results]) for index in range(len(QUESTIONS))],
        "errors": [sum(user.errors[index] for user in results) for index in range(len(QUESTIONS))],
        "error_samples": [sample for user in results for sample in user.error_samples][:_ERROR_SAMPLES],
        "cpu_share": cpu_share,
    }))


def run_worker(spec: WorkerSpec, pipe: Connection) -> None:
    uvloop.run(_work(spec, pipe))
