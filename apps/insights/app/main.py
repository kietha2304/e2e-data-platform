"""The insights app: the front page at /, the sellers' page at /seller, the
buyers' at /buyer, the API behind those two, and the internal page with its own
API at /internal/ (internal/main.py).

Every data endpoint is about one shop (or one buyer), named in the path. The
endpoint validates its parameters, runs one fixed statement on one table
(queries.py) and shapes the rows. Nothing a caller sends reaches the engine as SQL.

There is no login. In a real seller centre the shop would come from the
session and the path would not carry it; here a picker on each page stands in
for logging in.
"""

from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import date
from pathlib import Path as FilePath
from typing import Annotated

from fastapi import APIRouter, Depends, FastAPI, HTTPException, Path, Query, Request
from fastapi.responses import FileResponse, RedirectResponse

from app import payloads
from app.config import load_settings
from app.engine import Engine
from app.queries import Period, Queries
from app.status import Directory, Shop
from app.web import Answer, RevalidatedStaticFiles, add_common_parts
from internal.main import app as internal_app, engine as internal_engine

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
    # The internal page's engine too: a mounted app's own start-up is not run.
    await engine.start()
    await internal_engine.start()
    yield
    await internal_engine.stop()
    await engine.stop()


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


@api.get("/buyers")
async def search_buyers(
    q: Annotated[str, Query(pattern="^[0-9]{0,19}$", description="The first digits of a buyer's number.")] = "",
    limit: Annotated[int, Query(ge=1, le=50)] = 20,
):
    """The buyers whose number starts with q, those with the most orders first. For the picker."""
    return Answer({"buyers": await engine.fetch(queries.buyer_search(q, limit))})


@api.get("/buyers/{user_id}/overview")
async def buyer_overview(buyer: KnownBuyer):
    status = await directory.market(buyer["market_code"])
    return Answer(buyer | {"as_of_date": status["as_of_date"]})


@api.get("/buyers/{user_id}/monthly-spend")
async def buyer_monthly_spend(user_id: UserId, buyer: KnownBuyer, months: Annotated[int, Query(ge=1, le=36)] = 12):
    return Answer(payloads.buyer_monthly_spend(buyer, await engine.fetch(queries.buyer_monthly_spend(user_id, months))))


@api.get("/buyers/{user_id}/categories")
async def buyer_categories(user_id: UserId, buyer: KnownBuyer, limit: Annotated[int, Query(ge=1, le=50)] = 10):
    return Answer(payloads.buyer_categories(buyer, await engine.fetch(queries.buyer_categories(user_id, limit))))


app = FastAPI(title="Marketplace insights", lifespan=lifespan)
app.include_router(api)
add_common_parts(app, engine)
app.mount("/static", RevalidatedStaticFiles(directory=STATIC), name="static")
app.mount("/internal", internal_app, name="internal")


@app.get("/", include_in_schema=False)
async def front_page(request: Request):
    # The seller page used to be here. Links to it keep their shop: /?shop=4653.
    if "shop" in request.query_params:
        return RedirectResponse(f"/seller?{request.url.query}")
    return FileResponse(STATIC / "home.html", headers={"Cache-Control": "no-cache"})


@app.get("/seller", include_in_schema=False)
async def seller_page():
    # Revalidated on every load, so a new build of the page shows at once.
    return FileResponse(STATIC / "index.html", headers={"Cache-Control": "no-cache"})


@app.get("/buyer", include_in_schema=False)
async def buyer_page():
    return FileResponse(STATIC / "buyer.html", headers={"Cache-Control": "no-cache"})
