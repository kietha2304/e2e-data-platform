"""Load test for the merchant insights stack.

    python -m loadtest --mode sql  --output /results/sql.json
    python -m loadtest --mode http --api-url http://insights:8000 --output /results/http.json

sql mode sends the dashboard's statements straight to the engine over the
MySQL protocol; http mode calls the API. Both simulate users who open the
dashboard of one shop after another: the page's nine questions in order, each
sent as soon as the last is answered, then the next shop. It runs each
concurrency level for a fixed time after a warm-up and reports, per level and
per question, queries per second and latency percentiles.

How it keeps the measurement honest:

- A latency runs from just before a query is sent until its whole answer
  has been read.
- Each user has its own connection, opened before the clock starts, and its
  own result lists. Users share no lock, pool or queue inside the tool.
- The users of a level are spread over several processes, and each process
  reports how much of a core it used. A process near a full core means the
  load generator, not the engine, set the pace; the report says so.

The engine is found through the same environment variables as the API
(INSIGHTS_ENGINE_HOST and the rest; see README.md). http mode needs them too:
it reads the list of shops from shop_overview before it starts.
"""

import argparse
import asyncio
import json
import math
import multiprocessing
import os
import platform
import sys
import time
from array import array
from datetime import date, datetime, timezone
from itertools import accumulate
from multiprocessing.connection import wait

import asyncmy

from app.config import Settings, load_settings
from app.engine import connection_options
from loadtest.page import QUESTIONS
from loadtest.worker import Schedule, WorkerSpec, run_worker

# A process that used more than this share of one core is taken to have been
# the bottleneck. An event loop has one thread, so one core is its ceiling.
CLIENT_CPU_CEILING = 0.85
# Time the workers get to open their connections and, later, to hand in
# their results after the window has closed.
CONNECT_SECONDS = 60
HAND_IN_SECONDS = 30


def parse_levels(text: str) -> list[int]:
    levels = [int(part) for part in text.split(",")]
    if not levels or min(levels) < 1:
        raise argparse.ArgumentTypeError("levels are whole numbers of users, at least 1")
    return levels


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="python -m loadtest", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--mode", required=True, choices=("sql", "http"))
    parser.add_argument("--levels", type=parse_levels, default=[1, 10, 25, 50, 100],
                        help="numbers of simultaneous users, comma-separated (default: 1,10,25,50,100)")
    parser.add_argument("--duration", type=float, default=30, help="seconds measured per level (default: 30)")
    parser.add_argument("--warmup", type=float, default=5, help="seconds run before measuring, per level (default: 5)")
    parser.add_argument("--processes", type=int, default=max(1, (os.cpu_count() or 2) // 2),
                        help="most client processes per level (default: half the cores)")
    parser.add_argument("--shops", choices=("weighted", "uniform"), default="weighted",
                        help="weighted: a shop is picked in proportion to the square root of its orders in the "
                             "last 30 days, so busy shops are asked for more often (default); uniform: every "
                             "shop equally often")
    parser.add_argument("--api-url", default="http://127.0.0.1:8000", help="http mode: where the API is")
    parser.add_argument("--output", help="write the full result as JSON to this path")
    parser.add_argument("--seed", type=int, default=1, help="makes the sequence of shops repeatable")
    options = parser.parse_args()
    if options.duration <= 0 or options.warmup < 0 or options.processes < 1:
        parser.error("--duration must be positive, --warmup not negative, --processes at least 1")
    # Found out now, not after the last level has run.
    if options.output and not os.access(os.path.dirname(os.path.abspath(options.output)), os.W_OK):
        parser.error(f"cannot write to {options.output}: its directory is missing or not writable")
    return options


async def read_shops(settings: Settings) -> list[tuple[int, date, int]]:
    """Every shop with its market's as-of date and its orders in the last 30 days.

    This is what the API holds in memory after warm-up (data_status and each
    shop's market), so sql mode can send what the API sends then: one
    statement per question, with literal dates.
    """
    location = ".".join(f"`{name}`" for name in settings.tables.split("."))
    connection = await asyncmy.connect(**connection_options(settings))
    try:
        async with connection.cursor() as cursor:
            await cursor.execute(f"SELECT market_code, as_of_date FROM {location}.data_status")
            as_of = dict(await cursor.fetchall())
            await cursor.execute(
                f"SELECT shop_id, market_code, orders_30d FROM {location}.shop_overview ORDER BY shop_id")
            return [(shop_id, as_of[market], orders or 0) for shop_id, market, orders in await cursor.fetchall()]
    finally:
        connection.close()


def percentile(sorted_values: array, fraction: float) -> float | None:
    """The value below which `fraction` of the measurements lie (nearest rank), in milliseconds."""
    if not sorted_values:
        return None
    rank = max(1, math.ceil(fraction * len(sorted_values)))
    return round(sorted_values[rank - 1] / 1000, 2)


def summarise(latencies: array, engine: array, errors: int, seconds: float) -> dict:
    ordered = array("I", sorted(latencies))
    summary = {
        "queries": len(ordered),
        "errors": errors,
        "qps": round(len(ordered) / seconds, 1),
        "latency_ms": {
            "p50": percentile(ordered, 0.50),
            "p95": percentile(ordered, 0.95),
            "p99": percentile(ordered, 0.99),
            "max": round(ordered[-1] / 1000, 2) if ordered else None,
            "mean": round(sum(ordered) / len(ordered) / 1000, 2) if ordered else None,
        },
    }
    if engine:
        # http mode only: the part of each request the API spent in the
        # engine, by the API's own clock. The rest is the API and the network.
        engine_ordered = array("I", sorted(engine))
        summary["engine_ms"] = {"p50": percentile(engine_ordered, 0.50), "p95": percentile(engine_ordered, 0.95)}
    return summary


def run_level(users: int, options: argparse.Namespace, settings: Settings, shops: list[tuple[int, date]],
              cumulative_weights: list[float] | None) -> dict:
    process_count = min(users, options.processes)
    # Fresh interpreters, so no worker inherits an event loop or a socket.
    context = multiprocessing.get_context("spawn")
    workers = []
    for number in range(process_count):
        share = users // process_count + (1 if number < users % process_count else 0)
        ours, theirs = context.Pipe()
        spec = WorkerSpec(
            mode=options.mode, users=share, seed=options.seed * 1000 + users * 10 + number, shops=shops,
            cumulative_weights=cumulative_weights, settings=settings, api_url=options.api_url,
            request_timeout_seconds=settings.query_timeout_seconds + 5)
        process = context.Process(target=run_worker, args=(spec, theirs), daemon=True)
        process.start()
        theirs.close()
        workers.append((process, ours))

    def collect(expected: str, seconds: float) -> list:
        """One message from every worker, or the run stops."""
        answers = {}
        deadline = time.monotonic() + seconds
        while len(answers) < len(workers):
            waiting = [pipe for _, pipe in workers if pipe not in answers]
            ready = wait(waiting, timeout=max(0.0, deadline - time.monotonic()))
            if not ready:
                raise SystemExit(f"A load-test process did not report '{expected}' in time.")
            for pipe in ready:
                try:
                    kind, payload = pipe.recv()
                except EOFError:
                    raise SystemExit("A load-test process stopped unexpectedly.") from None
                if kind != expected:
                    raise SystemExit(f"A load-test process could not start: {payload}")
                answers[pipe] = payload
        return [answers[pipe] for _, pipe in workers]

    try:
        collect("ready", CONNECT_SECONDS)
        # Every connection is open. Now the clock: the same instants for all
        # processes, a moment from now so that each has received them.
        warmup_start = time.time() + 0.5
        schedule = Schedule(warmup_start, warmup_start + options.warmup,
                            warmup_start + options.warmup + options.duration)
        for _, pipe in workers:
            pipe.send(schedule)
        results = collect("done", 0.5 + options.warmup + options.duration
                          + settings.query_timeout_seconds + HAND_IN_SECONDS)
    finally:
        for process, _ in workers:
            process.join(timeout=5)
            if process.is_alive():
                process.terminate()

    def joined(key: str, index: int) -> array:
        values = array("I")
        for result in results:
            values.frombytes(result[key][index])
        return values

    questions = {}
    all_latencies, all_engine, all_errors = array("I"), array("I"), 0
    for index, question in enumerate(QUESTIONS):
        latencies, engine = joined("latencies", index), joined("engine", index)
        errors = sum(result["errors"][index] for result in results)
        questions[question.name] = summarise(latencies, engine, errors, options.duration)
        all_latencies.extend(latencies)
        all_engine.extend(engine)
        all_errors += errors

    cpu_shares = [result["cpu_share"] for result in results]
    return {
        "users": users,
        "processes": process_count,
        **summarise(all_latencies, all_engine, all_errors, options.duration),
        "client_cpu": {
            # Shares of one core. busiest is what matters: a process cannot
            # use more than one core however many the machine has.
            "busiest_process": round(max(cpu_shares), 3),
            "all_processes": round(sum(cpu_shares), 3),
        },
        "client_limited": max(cpu_shares) >= CLIENT_CPU_CEILING,
        "error_samples": [sample for result in results for sample in result["error_samples"]][:5],
        "questions": questions,
    }


def cell(value, width: int, digits: int = 1) -> str:
    if value is None:
        return "-".rjust(width)
    return (f"{value:,.{digits}f}" if isinstance(value, float) else f"{value:,}").rjust(width)


def latency_cells(summary: dict) -> str:
    latency = summary["latency_ms"]
    return "".join(cell(latency[key], 10) for key in ("p50", "p95", "p99", "max"))


def print_level(level: dict, show_engine: bool) -> None:
    engine = cell(level.get("engine_ms", {}).get("p50"), 12) if show_engine else ""
    flag = " *" if level["client_limited"] else ""
    print(f"{level['users']:>6}{cell(level['qps'], 10)}{latency_cells(level)}{engine}{cell(level['errors'], 9)}"
          f"{level['client_cpu']['busiest_process']:>11.0%}{flag}", flush=True)


def print_questions(levels: list[dict], show_engine: bool) -> None:
    print("\nBy question (latency in ms)")
    engine_heading = f"{'engine p50':>12}" if show_engine else ""
    print(f"{'users':>6}  {'question':<14}{'qps':>9}{'p50':>10}{'p95':>10}{'p99':>10}{'max':>10}"
          f"{engine_heading}{'errors':>9}")
    for level in levels:
        for name, summary in level["questions"].items():
            engine = cell(summary.get("engine_ms", {}).get("p50"), 12) if show_engine else ""
            print(f"{level['users']:>6}  {name:<14}{cell(summary['qps'], 9)}{latency_cells(summary)}{engine}"
                  f"{cell(summary['errors'], 9)}")
        print()


def main() -> None:
    options = parse_arguments()
    settings = load_settings()
    shops_and_orders = asyncio.run(read_shops(settings))
    if not shops_and_orders:
        raise SystemExit(f"{settings.tables}.shop_overview has no shops to ask about.")
    shops = [(shop_id, as_of) for shop_id, as_of, _ in shops_and_orders]
    cumulative_weights = None
    if options.shops == "weighted":
        # The square root keeps the largest shops from taking nearly all the
        # traffic; the 1 keeps a shop without orders in the draw.
        cumulative_weights = list(accumulate(math.sqrt(orders) + 1 for _, _, orders in shops_and_orders))

    show_engine = options.mode == "http"
    engine_address = f"{settings.engine_host}:{settings.engine_port}"
    target = f"the API at {options.api_url}" if show_engine else f"the engine at {engine_address}"
    print(f"Load test, {options.mode} mode: {target}, tables in {settings.tables}")
    print(f"{len(shops):,} shops picked {options.shops}, {len(QUESTIONS)} questions per page load, "
          f"{options.duration:g} s per level after {options.warmup:g} s warm-up, "
          f"up to {options.processes} client processes\n")
    engine_heading = f"{'engine p50':>12}" if show_engine else ""
    print(f"{'users':>6}{'qps':>10}{'p50 ms':>10}{'p95 ms':>10}{'p99 ms':>10}{'max ms':>10}"
          f"{engine_heading}{'errors':>9}{'client CPU':>11}")

    started_at = datetime.now(timezone.utc)
    levels = []
    for users in options.levels:
        level = run_level(users, options, settings, shops, cumulative_weights)
        levels.append(level)
        print_level(level, show_engine)

    if show_engine:
        print("\nengine p50: the part of a request the API spent waiting for the engine, by the API's clock.")
    print("client CPU: the busiest load-test process, as a share of the one core it can use.")
    if any(level["client_limited"] for level in levels):
        print(f"* At this level a load-test process used {CLIENT_CPU_CEILING:.0%} of a core or more: the load "
              "generator was probably the limit, not what it was testing. Run again with more --processes.")
    for level in levels:
        for sample in level["error_samples"]:
            print(f"error at {level['users']} users: {sample}")
    print_questions(levels, show_engine)

    if options.output:
        result = {
            "started_at": started_at.isoformat(timespec="seconds"),
            "mode": options.mode,
            "target": {"engine": engine_address, "tables": settings.tables,
                       "api_url": options.api_url if show_engine else None},
            "settings": {"levels": options.levels, "duration_seconds": options.duration,
                         "warmup_seconds": options.warmup, "max_processes": options.processes,
                         "shops": len(shops), "shop_choice": options.shops, "seed": options.seed,
                         "questions": [question.name for question in QUESTIONS]},
            "client": {"cores": os.cpu_count(), "python": platform.python_version(), "machine": platform.machine()},
            "levels": levels,
        }
        with open(options.output, "w", encoding="utf-8") as file:
            json.dump(result, file, indent=2)
            file.write("\n")
        print(f"Full result written to {options.output}")


if __name__ == "__main__":
    sys.exit(main())
