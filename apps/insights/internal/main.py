"""The internal insights page: the marts, for the marketplace's own teams.

app.main serves it at /internal/. It has a StarRocks user and a connection pool
of its own: the questions sellers and buyers ask go through a user that cannot
read the marts.

The page asks one question per card (cards.py) for a market and a period. It
sends a market code and a number of months; the dates are worked out here.

There is no login: anyone who can reach that address sees every market's
figures, so it must stay inside the company.
"""

import asyncio
import time
from dataclasses import dataclass
from datetime import date
from pathlib import Path as FilePath
from typing import Annotated, Literal

from fastapi import APIRouter, FastAPI, HTTPException, Query
from fastapi.responses import FileResponse

from app.config import load_internal_settings
from app.engine import Engine, EngineUnavailable
from app.queries import Period, Statement
from app.web import Answer, RevalidatedStaticFiles, add_common_parts
from internal.cards import CARDS, TABS, Statements

STATIC = FilePath(__file__).parent / "static"
# What both pages use: the style sheet and the script's common parts.
SHARED_STATIC = FilePath(__file__).parent.parent / "app" / "static"

STATUS_SECONDS = 60
BUILT_SECONDS = 600

settings = load_internal_settings()
statements = Statements(settings.tables)
# Started and stopped by app.main.
engine = Engine(settings)


class Remembered:
    """The rows of a statement, read again when they are older than `seconds`.
    Requests that arrive while it is being read wait for the same answer."""

    def __init__(self, sql: str, seconds: int):
        self._statement = Statement(sql, None)
        self._seconds = seconds
        self._rows: list[dict] = []
        self._expires = 0.0
        self._lock = asyncio.Lock()

    async def rows(self) -> list[dict]:
        async with self._lock:
            if time.monotonic() >= self._expires:
                self._rows = await engine.fetch(self._statement)
                self._expires = time.monotonic() + self._seconds
            return self._rows


status = Remembered(statements.status, STATUS_SECONDS)
built = {tab: Remembered(statements.built(tab), BUILT_SECONDS) for tab in TABS}


def first_of_month(day: date, months_later: int = 0) -> date:
    month = day.year * 12 + day.month - 1 + months_later
    return date(month // 12, month % 12 + 1, 1)


@dataclass(frozen=True)
class Scope:
    """A market (or all of them) and a period of whole months, the newest one still running."""

    market: str
    period: Period
    data_start_date: date

    @classmethod
    def of(cls, market: str, months: int, markets: list[dict]) -> "Scope":
        chosen = [row for row in markets if market in ("", row["market_code"])]
        # The markets' days end at different hours. With all of them together the
        # newest day is the furthest market's, so none of its figures are left out.
        as_of = max(row["as_of_date"] for row in chosen)
        period = Period(first_of_month(as_of, 1 - months), as_of)
        return cls(market, period, max(row["data_start_date"] for row in chosen))

    @property
    def comparable(self) -> bool:
        """Whether the data covers the whole period before this one."""
        return self.period.before().start >= self.data_start_date

    @property
    def first_full_month(self) -> date:
        start = self.data_start_date
        return start if start.day == 1 else first_of_month(start, 1)

    def params(self) -> dict:
        return {"market": self.market, "start": self.period.start, "end": self.period.end,
                "before_start": self.period.before().start, "first_full_month": self.first_full_month}

    def about(self) -> dict:
        before = self.period.before()
        return {"market": self.market,
                "period": {"start": self.period.start, "end": self.period.end, "days": self.period.days},
                "before": {"start": before.start, "end": before.end, "comparable": self.comparable},
                "data_start_date": self.data_start_date}


async def known_markets() -> list[dict]:
    markets = await status.rows()
    if not markets:
        raise EngineUnavailable("the marts hold no days yet")
    return markets


api = APIRouter(prefix="/api")


@api.get("/status")
async def read_status():
    """The markets, and the days the data covers in each."""
    return Answer({"markets": await known_markets()})


@api.get("/cards/{key}")
async def read_card(
    key: str,
    market: Annotated[str, Query(pattern="^([A-Z]{2})?$", description="A market's code. Empty for all of them.")] = "",
    months: Annotated[Literal["1", "3", "6", "12"], Query(description="Months, the current one included.")] = "3",
):
    """The rows behind one card of the page."""
    if key not in CARDS:
        raise HTTPException(404, "No such card.")
    markets = await known_markets()
    if market and market not in {row["market_code"] for row in markets}:
        raise HTTPException(404, "No such market.")
    scope = Scope.of(market, int(months), markets)
    rows = await engine.fetch(Statement(statements.card(key), scope.params()))
    return Answer(scope.about() | {"mart": CARDS[key].mart, "rows": rows})


@api.get("/built/{tab}")
async def read_built(tab: str):
    """When each mart of a tab was last built, in UTC. At most ten minutes old."""
    if tab not in built:
        raise HTTPException(404, "No such tab.")
    return Answer({"built": {row["mart"]: row["built_at"] for row in await built[tab].rows()}})


app = FastAPI(title="Internal insights", openapi_url=None)
app.include_router(api)
add_common_parts(app, engine)
app.mount("/static", RevalidatedStaticFiles(directory=STATIC), name="static")
app.mount("/shared", RevalidatedStaticFiles(directory=SHARED_STATIC), name="shared")


@app.get("/", include_in_schema=False)
async def page():
    # Revalidated on every load, so a new build of the page shows at once.
    return FileResponse(STATIC / "index.html", headers={"Cache-Control": "no-cache"})
