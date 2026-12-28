"""The questions one load of the dashboard asks.

Each has two forms: the statement the API runs for it once it knows the
shop's market (sql mode sends that straight to the engine, with the as-of
date the load test read from shop_overview) and the API call the page makes
(http mode). The parameters are the page's defaults; keep them in step with SECTIONS in
app/static/app.js.
"""

from collections.abc import Callable
from dataclasses import dataclass
from datetime import date

from app.queries import Period, Queries, Statement


def _month(as_of: date) -> Period:
    """The period the page opens with: the last 30 days of the shop's market."""
    return Period.last(30, as_of)


@dataclass(frozen=True)
class Question:
    name: str
    # From the statements, a shop id and that shop's as-of date.
    statement: Callable[[Queries, int, date], Statement]
    path: str


QUESTIONS = (
    Question("overview", lambda q, shop, as_of: q.shop(shop), "/api/shops/{shop}/overview"),
    Question("sales", lambda q, shop, as_of: q.sales(shop, _month(as_of)), "/api/shops/{shop}/sales?days=30"),
    Question("products", lambda q, shop, as_of: q.top_products(shop, _month(as_of), 10),
             "/api/shops/{shop}/products?days=30&limit=10"),
    Question("traffic", lambda q, shop, as_of: q.traffic(shop, _month(as_of)), "/api/shops/{shop}/traffic?days=30"),
    Question("ads", lambda q, shop, as_of: q.ads(shop, _month(as_of)), "/api/shops/{shop}/ads?days=30"),
    Question("operations", lambda q, shop, as_of: q.operations(shop, _month(as_of)), "/api/shops/{shop}/operations?days=30"),
    Question("wallet", lambda q, shop, as_of: q.wallet(shop, _month(as_of)), "/api/shops/{shop}/wallet?days=30"),
    Question("stock_alerts", lambda q, shop, as_of: q.stock_alerts(shop, 10), "/api/shops/{shop}/stock-alerts?limit=10"),
    Question("ratings", lambda q, shop, as_of: q.ratings(shop, 5), "/api/shops/{shop}/ratings?limit=5"),
)
