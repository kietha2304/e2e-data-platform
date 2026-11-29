"""The merchant insights API and the dashboard it serves.

Every data endpoint is about one shop (or one buyer), named in the path. The
endpoint validates its parameters, runs one fixed statement on one table
(queries.py) and shapes the rows. Nothing a caller sends reaches the engine as SQL.

There is no login. In a real seller centre the shop would come from the
session and the path would not carry it; here the dashboard's shop picker
stands in for logging in.
"""

import asyncio
import json
import time
from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path as FilePath
from typing import Annotated

from fastapi import APIRouter, Depends, FastAPI, HTTPException, Path, Query, Request
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from starlette.datastructures import MutableHeaders

from app import payloads
from app.config import load_settings
from app.engine import Engine, EngineUnavailable, RequestTiming, request_timing
from app.queries import Period, Queries, Statement
from app.status import Directory, Shop

STATIC = FilePath(__file__).parent / "static"

# The longest period one request may ask for, and the earliest day it may
# start on. They bound how much one request can make the engine read.
MAX_PERIOD_DAYS = 366
EARLIEST_START = date(2000, 1, 1)
DEFAULT_PERIOD_DAYS = 7
# Ids are BIGINT in the tables.
MAX_ID = 2**63 - 1

settings = load_settings()
queries = Queries(settings.tables)
engine = Engine(settings)
directory = Directory(engine, queries)


@asynccontextmanager
async def lifespan(_: FastAPI):
    await engine.start()
    yield
    await engine.stop()


class ServerTiming:
    """Adds a Server-Timing header to every API answer.

    engine: what the request's query took in the engine, from sending it to
    having read the whole result. total: the whole request in this process,
    which adds validation, waiting for a pooled connection, shaping and
    encoding. The dashboard reads both for its footer, and browsers show them
    in their network panel.
    """

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or not scope["path"].startswith("/api/"):
            await self.app(scope, receive, send)
            return
        started = time.perf_counter()
        timing = RequestTiming()
        token = request_timing.set(timing)

        async def send_with_timing(message):
            if message["type"] == "http.response.start":
                total_ms = (time.perf_counter() - started) * 1000
                MutableHeaders(scope=message).append(
                    "Server-Timing", f"engine;dur={timing.engine_seconds * 1000:.2f}, total;dur={total_ms:.2f}")
            await send(message)

        try:
            await self.app(scope, receive, send_with_timing)
        finally:
            request_timing.reset(token)


def _encode(value):
    # Amounts leave as JSON numbers. A double holds every amount these
    # tables can hold to the cent, and the dashboard only displays them.
    if isinstance(value, Decimal):
        return float(value)
    if isinstance(value, (date, datetime)):
        return value.isoformat()
    raise TypeError(f"cannot encode {type(value).__name__}")


class Answer(JSONResponse):
    """JSON for rows as the driver returns them: with decimals and dates."""

    def __init__(self, content):
        # These are one seller's business figures: no shared cache may keep them.
        super().__init__(content, headers={"Cache-Control": "no-store"})

    def render(self, content) -> bytes:
        return json.dumps(content, default=_encode, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


@dataclass(frozen=True)
class RequestedPeriod:
    """A period as the caller gave it: a number of days, or a first and last day."""

    days: int
    start: date | None = None
    end: date | None = None

    def resolve(self, as_of: date) -> Period:
        """The days it means for a shop whose "today" is as_of."""
        if self.start is None:
            return Period.last(self.days, as_of)
        return Period.between(self.start, self.end, as_of)


def requested_period(
    days: Annotated[int | None, Query(ge=1, le=MAX_PERIOD_DAYS,
                                      description="The last N days up to the shop's as-of date.")] = None,
    start: Annotated[date | None, Query(description="First day, with end. Instead of days.")] = None,
    end: Annotated[date | None, Query(description="Last day, with start.")] = None,
) -> RequestedPeriod:
    if start is None and end is None:
        return RequestedPeriod(days or DEFAULT_PERIOD_DAYS)
    if days is not None:
        raise HTTPException(422, "Give either days, or start and end.")
    if start is None or end is None:
        raise HTTPException(422, "start and end go together.")
    if end < start:
        raise HTTPException(422, "end is before start.")
    if start < EARLIEST_START:
        raise HTTPException(422, f"start is before {EARLIEST_START}.")
    if (end - start).days + 1 > MAX_PERIOD_DAYS:
        raise HTTPException(422, f"A period is at most {MAX_PERIOD_DAYS} days.")
    return RequestedPeriod((end - start).days + 1, start, end)


ShopId = Annotated[int, Path(ge=1, le=MAX_ID)]
UserId = Annotated[int, Path(ge=1, le=MAX_ID)]
PeriodAsked = Annotated[RequestedPeriod, Depends(requested_period)]


async def known_shop(shop_id: ShopId) -> Shop:
    """The shop's currency and dates, from memory after the first time. 404 for a shop that does not exist."""
    shop = await directory.shop(shop_id)
    if shop is None:
        raise HTTPException(404, "No such shop.")
    return shop


KnownShop = Annotated[Shop, Depends(known_shop)]


async def known_buyer(user_id: UserId) -> dict:
    rows = await engine.fetch(queries.buyer(user_id))
    if not rows:
        raise HTTPException(404, "No such buyer.")
    return rows[0]


KnownBuyer = Annotated[dict, Depends(known_buyer)]

api = APIRouter(prefix="/api")


@api.get("/shops")
async def search_shops(
    q: Annotated[str, Query(max_length=80, description="Part of a shop's name or id.")] = "",
    limit: Annotated[int, Query(ge=1, le=50)] = 20,
):
    """The shops whose name or id contains q, largest first. For the picker."""
    return Answer(payloads.shops(await engine.fetch(queries.shop_search(q, limit))))


@api.get("/shops/{shop_id}/overview")
async def shop_overview(shop_id: ShopId):
    rows = await engine.fetch(queries.shop(shop_id))
    if not rows:
        raise HTTPException(404, "No such shop.")
    row = rows[0]
    # The row says which market the shop is in; the questions that follow
    # need not ask.
    directory.learn(shop_id, row["market_code"], row["currency_code"])
    status = await directory.market(row["market_code"])
    return Answer(payloads.overview(row, status["data_start_date"]))


@api.get("/shops/{shop_id}/sales")
async def shop_sales(shop_id: ShopId, shop: KnownShop, asked: PeriodAsked):
    period = asked.resolve(shop.as_of_date)
    return Answer(payloads.sales(shop, period, await engine.fetch(queries.sales(shop_id, period))))


@api.get("/shops/{shop_id}/products")
async def shop_top_products(shop_id: ShopId, shop: KnownShop, asked: PeriodAsked,
                            limit: Annotated[int, Query(ge=1, le=50)] = 10):
    period = asked.resolve(shop.as_of_date)
    return Answer(payloads.top_products(shop, period, await engine.fetch(queries.top_products(shop_id, period, limit))))


@api.get("/shops/{shop_id}/traffic")
async def shop_traffic(shop_id: ShopId, shop: KnownShop, asked: PeriodAsked):
    period = asked.resolve(shop.as_of_date)
    return Answer(payloads.traffic(shop, period, (await engine.fetch(queries.traffic(shop_id, period)))[0]))


@api.get("/shops/{shop_id}/ads")
async def shop_ads(shop_id: ShopId, shop: KnownShop, asked: PeriodAsked):
    period = asked.resolve(shop.as_of_date)
    return Answer(payloads.ads(shop, period, await engine.fetch(queries.ads(shop_id, period))))


@api.get("/shops/{shop_id}/operations")
async def shop_operations(shop_id: ShopId, shop: KnownShop, asked: PeriodAsked):
    period = asked.resolve(shop.as_of_date)
    return Answer(payloads.operations(shop, period, (await engine.fetch(queries.operations(shop_id, period)))[0]))


@api.get("/shops/{shop_id}/stock-alerts")
async def shop_stock_alerts(shop_id: ShopId, shop: KnownShop, limit: Annotated[int, Query(ge=1, le=100)] = 20):
    return Answer(payloads.stock_alerts(shop, await engine.fetch(queries.stock_alerts(shop_id, limit))))


@api.get("/shops/{shop_id}/wallet")
async def shop_wallet(shop_id: ShopId, shop: KnownShop, asked: PeriodAsked):
    period = asked.resolve(shop.as_of_date)
    return Answer(payloads.wallet(shop, period, await engine.fetch(queries.wallet(shop_id, period))))


@api.get("/shops/{shop_id}/ratings")
async def shop_ratings(shop_id: ShopId, shop: KnownShop, limit: Annotated[int, Query(ge=1, le=50)] = 5):
    return Answer(payloads.ratings(shop, await engine.fetch(queries.ratings(shop_id, limit))))


@api.get("/buyers/{user_id}/overview")
async def buyer_overview(buyer: KnownBuyer):
    return Answer(buyer)


@api.get("/buyers/{user_id}/monthly-spend")
async def buyer_monthly_spend(user_id: UserId, buyer: KnownBuyer, months: Annotated[int, Query(ge=1, le=36)] = 12):
    return Answer(payloads.buyer_monthly_spend(buyer, await engine.fetch(queries.buyer_monthly_spend(user_id, months))))


@api.get("/buyers/{user_id}/categories")
async def buyer_categories(user_id: UserId, buyer: KnownBuyer, limit: Annotated[int, Query(ge=1, le=50)] = 10):
    return Answer(payloads.buyer_categories(buyer, await engine.fetch(queries.buyer_categories(user_id, limit))))


app = FastAPI(title="Merchant insights", lifespan=lifespan)
app.add_middleware(ServerTiming)
app.include_router(api)
class RevalidatedStaticFiles(StaticFiles):
    """The page's script and stylesheet, which the browser must check before reusing.

    Without a Cache-Control header a browser may keep a copy for hours. The
    page itself is always fetched fresh, so after an update it would run with
    yesterday's script: new buttons, and nothing listening to them.
    """

    def file_response(self, *args, **kwargs):
        response = super().file_response(*args, **kwargs)
        response.headers["Cache-Control"] = "no-cache"
        return response


app.mount("/static", RevalidatedStaticFiles(directory=STATIC), name="static")


@app.exception_handler(EngineUnavailable)
async def engine_unavailable(_: Request, __: EngineUnavailable):
    # The cause is in the log. The caller only needs to know to try again.
    return JSONResponse({"detail": "The analytics engine is not available right now."}, status_code=503)


@app.get("/healthz", include_in_schema=False)
async def healthz():
    """Healthy when the engine answers a trivial query within three seconds."""
    try:
        await asyncio.wait_for(engine.fetch(Statement("SELECT 1", None)), timeout=3)
    except (EngineUnavailable, asyncio.TimeoutError):
        return JSONResponse({"status": "engine unreachable"}, status_code=503)
    return {"status": "ok"}


@app.get("/", include_in_schema=False)
async def dashboard():
    # Revalidated on every load, so a new build of the page shows at once.
    return FileResponse(STATIC / "index.html", headers={"Cache-Control": "no-cache"})
