"""What the API keeps in memory so that no statement has to join for it.

Two small things, per worker process:

- data_status: what "today" is in each market and how far back the data
  goes. Six rows, re-read once a minute.
- each shop's market and currency, asked for once. A shop never changes
  market, so the answer is kept for as long as the process lives.

With both in hand, a question about a period is one statement on one table
with literal dates.
"""

import asyncio
import time
from dataclasses import dataclass
from datetime import date

from app.engine import Engine, EngineUnavailable
from app.queries import Queries

_STATUS_SECONDS = 60
# Beyond this many remembered shops the memory is emptied and learned again.
# A shop costs one small statement to relearn.
_MOST_SHOPS = 500_000


@dataclass(frozen=True)
class Shop:
    """What must be known about a shop before asking about a period of it."""

    currency_code: str
    as_of_date: date
    data_start_date: date


class Directory:
    def __init__(self, engine: Engine, queries: Queries):
        self._engine = engine
        self._queries = queries
        self._status: dict[str, dict] = {}
        self._status_expires = 0.0
        self._markets: dict[int, tuple[str, str]] = {}
        self._reading: dict[object, asyncio.Future] = {}

    async def _once(self, key, read):
        """Runs read() once for all the requests that need it at the same
        moment: opening a tab sends several requests for one shop together."""
        reading = self._reading.get(key)
        if reading is None:
            reading = asyncio.ensure_future(read())
            self._reading[key] = reading
            reading.add_done_callback(lambda _: self._reading.pop(key, None))
        # Shielded: one request going away must not cancel the read the
        # others are waiting for.
        return await asyncio.shield(reading)

    async def _read_status(self) -> dict[str, dict]:
        rows = await self._engine.fetch(self._queries.data_status())
        self._status = {row["market_code"]: row for row in rows}
        self._status_expires = time.monotonic() + _STATUS_SECONDS
        return self._status

    async def _read_market(self, shop_id: int) -> tuple[str, str] | None:
        rows = await self._engine.fetch(self._queries.shop_market(shop_id))
        if not rows:
            return None
        self.learn(shop_id, rows[0]["market_code"], rows[0]["currency_code"])
        return self._markets[shop_id]

    def learn(self, shop_id: int, market_code: str, currency_code: str) -> None:
        if len(self._markets) >= _MOST_SHOPS:
            self._markets.clear()
        self._markets[shop_id] = (market_code, currency_code)

    async def market(self, market_code: str) -> dict:
        """The market's row of data_status, at most a minute old."""
        status = self._status
        if time.monotonic() >= self._status_expires:
            status = await self._once("data_status", self._read_status)
        if market_code not in status:
            raise EngineUnavailable(f"data_status has no row for market {market_code}")
        return status[market_code]

    async def shop(self, shop_id: int) -> Shop | None:
        """None when there is no such shop."""
        known = self._markets.get(shop_id)
        if known is None:
            known = await self._once(shop_id, lambda: self._read_market(shop_id))
            if known is None:
                return None
        market_code, currency_code = known
        status = await self.market(market_code)
        return Shop(currency_code, status["as_of_date"], status["data_start_date"])
