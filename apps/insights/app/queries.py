"""Every statement the app sends to the engine.

The API and the load test's sql mode both take their SQL from here, so the
load test measures exactly what the dashboard asks.

Rules the statements keep:

- The text is fixed. Only values change: a shop or buyer id, dates, a row
  limit. The API validates each of them before it gets here and the driver
  writes them into the text as literals, so nothing a caller types can
  become SQL.
- One table per statement, found by its key: the shop (or buyer) id first,
  then a range of dates given as literals. Nothing is joined. That is the
  cheapest thing to ask an engine for, and on Iceberg it lets the engine
  skip files and row groups by their minimum and maximum values. What "the
  last 30 days" means for a shop is worked out before the statement is
  built (see Period), from the as-of date the API keeps in memory.
- A statement works on the lakehouse's Iceberg tables and on ClickHouse's own
  tables alike, so the development stand-in (dev/) can take their place.
- Rates are never read from the daily rate columns. A rate over a period is
  the sum of the numerators over the sum of the denominators, so the
  statements return the sums and the API divides.
"""

import re
from dataclasses import dataclass
from datetime import date, timedelta
from typing import NamedTuple


class Statement(NamedTuple):
    sql: str
    params: dict | None


@dataclass(frozen=True)
class Period:
    """A run of whole days, first and last included."""

    start: date
    end: date

    @classmethod
    def last(cls, days: int, as_of: date) -> "Period":
        """The last `days` days of the data. as_of is the newest day in it,
        which is "today" for the shop."""
        return cls(as_of - timedelta(days=days - 1), as_of)

    @classmethod
    def between(cls, start: date, end: date, as_of: date) -> "Period":
        """From start to end, but not past as_of: later days have no data yet."""
        return cls(start, min(end, as_of))

    @property
    def days(self) -> int:
        return max(0, (self.end - self.start).days + 1)

    def before(self) -> "Period":
        """The period of the same length that ends the day before this one starts."""
        return Period(self.start - timedelta(days=self.days), self.start - timedelta(days=1))


# Every shop of a market carries the same two dates.
_MARKET_DATES = """
SELECT market_code, MAX(as_of_date) AS as_of_date, MIN(data_start_date) AS data_start_date
FROM {t}.shop_overview
GROUP BY market_code"""

_SHOP_SEARCH = """
SELECT shop_id, shop_name, market_code, shop_type, status
FROM {t}.shop_overview
WHERE %(text)s = ''
OR INSTR(lowerUTF8(shop_name), %(text)s) > 0
OR INSTR(CAST(shop_id AS VARCHAR), %(text)s) > 0
ORDER BY CASE WHEN CAST(shop_id AS VARCHAR) = %(text)s THEN 0 ELSE 1 END, sales_30d DESC, shop_id
LIMIT %(limit)s"""

_SHOP_MARKET = """
SELECT market_code, currency_code
FROM {t}.shop_overview
WHERE shop_id = %(shop_id)s"""

_SHOP = """
SELECT shop_id, shop_name, market_code, currency_code, shop_type, status, joined_date, rating_average,
rating_count, follower_count, active_products, wallet_balance, escrow_pending_amount, ad_credit_balance,
penalty_points_quarter, sales_today, orders_today, sales_yesterday, orders_yesterday, sales_7d, orders_7d,
sales_prev_7d, orders_prev_7d, sales_30d, orders_30d, sales_prev_30d, orders_prev_30d, visitors_30d,
as_of_date, data_start_date, refreshed_at
FROM {t}.shop_overview
WHERE shop_id = %(shop_id)s"""

_SALES = """
SELECT order_date, orders, buyers, new_buyers, units_sold, sales_amount, cancelled_orders, cancelled_amount,
completed_orders, shop_voucher_amount, refund_amount
FROM {t}.shop_sales_daily
WHERE shop_id = %(shop_id)s AND order_date BETWEEN %(start)s AND %(end)s
ORDER BY order_date"""

_TOP_PRODUCTS = """
SELECT product_id, MAX(product_title) AS product_title, SUM(units_sold) AS units_sold,
SUM(sales_amount) AS sales_amount, SUM(orders) AS orders, SUM(page_views) AS page_views,
SUM(add_to_carts) AS add_to_carts
FROM {t}.shop_product_daily
WHERE shop_id = %(shop_id)s AND activity_date BETWEEN %(start)s AND %(end)s
GROUP BY product_id
ORDER BY SUM(sales_amount) DESC, SUM(units_sold) DESC, product_id
LIMIT %(limit)s"""

_TRAFFIC = """
SELECT SUM(impressions) AS impressions, SUM(page_views) AS page_views, SUM(unique_visitors) AS visits,
SUM(add_to_carts) AS add_to_carts, SUM(orders) AS orders, SUM(buyers) AS buyers
FROM {t}.shop_traffic_daily
WHERE shop_id = %(shop_id)s AND traffic_date BETWEEN %(start)s AND %(end)s"""

_ADS = """
SELECT campaign_type, SUM(impressions) AS impressions, SUM(clicks) AS clicks, SUM(spend) AS spend,
SUM(orders) AS orders, SUM(items_sold) AS items_sold, SUM(sales_amount) AS sales_amount
FROM {t}.shop_ads_daily
WHERE shop_id = %(shop_id)s AND stat_date BETWEEN %(start)s AND %(end)s
GROUP BY campaign_type
ORDER BY campaign_type"""

# The two averages are weighted by what they are averages of, so that a day
# with one shipment does not count as much as a day with a hundred.
_OPERATIONS = """
SELECT SUM(orders_shipped) AS orders_shipped, SUM(late_shipments) AS late_shipments,
SUM(average_hours_to_ship * orders_shipped) AS hours_to_ship_total,
SUM(orders_placed) AS orders_placed, SUM(cancelled_by_seller) AS cancelled_by_seller,
SUM(chats) AS chats, SUM(chats_answered) AS chats_answered,
SUM(average_first_response_minutes * chats_answered) AS response_minutes_total,
SUM(returns_requested) AS returns_requested
FROM {t}.shop_operations_daily
WHERE shop_id = %(shop_id)s AND activity_date BETWEEN %(start)s AND %(end)s"""

# The totals are window sums so that they cover every alert of the shop while
# LIMIT cuts the list. Out of stock comes first, then what sells fastest.
_STOCK_ALERTS = """
SELECT variant_id, product_id, product_title, variant_name, sku, quantity_on_hand, reorder_point,
units_sold_30d, days_of_cover, alert_level,
COUNT(*) OVER () AS alerts_total,
SUM(CASE WHEN alert_level = 'out_of_stock' THEN 1 ELSE 0 END) OVER () AS out_of_stock_total
FROM {t}.shop_stock_alerts
WHERE shop_id = %(shop_id)s
ORDER BY CASE WHEN alert_level = 'out_of_stock' THEN 0 ELSE 1 END, units_sold_30d DESC, variant_id
LIMIT %(limit)s"""

_WALLET = """
SELECT activity_date, order_income, withdrawals, ad_top_ups, penalties, adjustments, net_change, closing_balance
FROM {t}.shop_wallet_daily
WHERE shop_id = %(shop_id)s AND activity_date BETWEEN %(start)s AND %(end)s
ORDER BY activity_date"""

# The star counts are window sums for the same reason as in the stock alerts.
# The products with the lowest average come first: those are the ones a
# seller can do something about.
_RATINGS = """
SELECT product_id, product_title, rating_count, rating_average, replied_count,
COUNT(*) OVER () AS rated_products,
SUM(five_star) OVER () AS five_star, SUM(four_star) OVER () AS four_star, SUM(three_star) OVER () AS three_star,
SUM(two_star) OVER () AS two_star, SUM(one_star) OVER () AS one_star, SUM(replied_count) OVER () AS replied_total
FROM {t}.shop_ratings
WHERE shop_id = %(shop_id)s
ORDER BY rating_average, rating_count DESC, product_id
LIMIT %(limit)s"""

# A buyer is found by number only: the table has nothing else to know them by.
_BUYER_SEARCH = """
SELECT user_id, market_code, orders
FROM {t}.buyer_overview
WHERE %(digits)s = '' OR INSTR(CAST(user_id AS VARCHAR), %(digits)s) = 1
ORDER BY CASE WHEN CAST(user_id AS VARCHAR) = %(digits)s THEN 0 ELSE 1 END, orders DESC, user_id
LIMIT %(limit)s"""

_BUYER = """
SELECT user_id, market_code, currency_code, member_since, orders, completed_orders, total_spent, total_saved,
coin_balance, favourite_category, last_order_date
FROM {t}.buyer_overview
WHERE user_id = %(user_id)s"""

# "The last N months" is the N newest months in which the buyer ordered.
_BUYER_MONTHLY_SPEND = """
SELECT order_month, orders, spent, saved
FROM {t}.buyer_monthly_spend
WHERE user_id = %(user_id)s
ORDER BY order_month DESC
LIMIT %(months)s"""

_BUYER_CATEGORIES = """
SELECT category_name, orders, units, spent
FROM {t}.buyer_category_spend
WHERE user_id = %(user_id)s
ORDER BY spent DESC, category_name
LIMIT %(limit)s"""


def table(location: str, name: str) -> str:
    """How a statement names a table. location is plain names (config.py checks), quoted
    here so that a name that is also a keyword still works.

    ClickHouse knows a table of the lakehouse by its database and one name, in
    which the namespace is a part: lakehouse.`serving.shop_overview`."""
    database, _, namespace = location.partition(".")
    return f"`{database}`.`{namespace}.{name}`" if namespace else f"`{database}`.`{name}`"


class Queries:
    """The statements, bound to where the tables are."""

    def __init__(self, tables: str):
        def at(template: str) -> str:
            return re.sub(r"\{t\}\.(\w+)", lambda found: table(tables, found[1]), template).strip()

        self._market_dates = at(_MARKET_DATES)
        self._shop_search = at(_SHOP_SEARCH)
        self._shop_market = at(_SHOP_MARKET)
        self._shop = at(_SHOP)
        self._sales = at(_SALES)
        self._top_products = at(_TOP_PRODUCTS)
        self._traffic = at(_TRAFFIC)
        self._ads = at(_ADS)
        self._operations = at(_OPERATIONS)
        self._stock_alerts = at(_STOCK_ALERTS)
        self._wallet = at(_WALLET)
        self._ratings = at(_RATINGS)
        self._buyer_search = at(_BUYER_SEARCH)
        self._buyer = at(_BUYER)
        self._buyer_monthly_spend = at(_BUYER_MONTHLY_SPEND)
        self._buyer_categories = at(_BUYER_CATEGORIES)

    @staticmethod
    def _in(shop_id: int, period: Period) -> dict:
        return {"shop_id": shop_id, "start": period.start, "end": period.end}

    def market_dates(self) -> Statement:
        """What "today" is in each market. Six rows; the API re-reads them once a minute."""
        return Statement(self._market_dates, None)

    def shop_search(self, text: str, limit: int) -> Statement:
        return Statement(self._shop_search, {"text": text.strip().lower(), "limit": limit})

    def shop_market(self, shop_id: int) -> Statement:
        """Asked once per shop: a shop's market and currency never change."""
        return Statement(self._shop_market, {"shop_id": shop_id})

    def shop(self, shop_id: int) -> Statement:
        return Statement(self._shop, {"shop_id": shop_id})

    def sales(self, shop_id: int, period: Period) -> Statement:
        """The period's days and those of the period before it, for the change against it."""
        return Statement(self._sales, {"shop_id": shop_id, "start": period.before().start, "end": period.end})

    def top_products(self, shop_id: int, period: Period, limit: int) -> Statement:
        return Statement(self._top_products, self._in(shop_id, period) | {"limit": limit})

    def traffic(self, shop_id: int, period: Period) -> Statement:
        return Statement(self._traffic, self._in(shop_id, period))

    def ads(self, shop_id: int, period: Period) -> Statement:
        return Statement(self._ads, self._in(shop_id, period))

    def operations(self, shop_id: int, period: Period) -> Statement:
        return Statement(self._operations, self._in(shop_id, period))

    def stock_alerts(self, shop_id: int, limit: int) -> Statement:
        return Statement(self._stock_alerts, {"shop_id": shop_id, "limit": limit})

    def wallet(self, shop_id: int, period: Period) -> Statement:
        return Statement(self._wallet, self._in(shop_id, period))

    def ratings(self, shop_id: int, limit: int) -> Statement:
        return Statement(self._ratings, {"shop_id": shop_id, "limit": limit})

    def buyer_search(self, digits: str, limit: int) -> Statement:
        return Statement(self._buyer_search, {"digits": digits, "limit": limit})

    def buyer(self, user_id: int) -> Statement:
        return Statement(self._buyer, {"user_id": user_id})

    def buyer_monthly_spend(self, user_id: int, months: int) -> Statement:
        return Statement(self._buyer_monthly_spend, {"user_id": user_id, "months": months})

    def buyer_categories(self, user_id: int, limit: int) -> Statement:
        return Statement(self._buyer_categories, {"user_id": user_id, "limit": limit})
