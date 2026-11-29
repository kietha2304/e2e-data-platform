"""Turns the rows a statement returns into the JSON the API answers with.

No I/O here. A shop without rows in a table is an ordinary case: the lists
come out empty and the sums zero.

All rates and changes are fractions (0.25 is 25%). Where there is nothing to
divide by, or the data does not go back far enough to compare with, the
value is null and the dashboard shows a dash, not a zero.
"""

from datetime import date, timedelta

from app.queries import Period
from app.status import Shop

# The marketplace's targets for a shop's operations. A shop that misses them
# collects penalty points.
OPERATION_TARGETS = (
    ("late_shipment_rate", "late_shipments", "orders_shipped", "below", 0.10),
    ("non_fulfilment_rate", "cancelled_by_seller", "orders_placed", "below", 0.05),
    ("chat_response_rate", "chats_answered", "chats", "above", 0.80),
)


def _ratio(numerator, denominator) -> float | None:
    if not denominator:
        return None
    return round(float(numerator or 0) / float(denominator), 4)


def _change(current, previous) -> float | None:
    """How much larger `current` is than `previous`, or None when there is
    nothing to compare with."""
    if not previous:
        return None
    return round((float(current or 0) - float(previous)) / float(previous), 4)


def _total(rows: list[dict], column: str):
    return sum(row[column] or 0 for row in rows)


def _days(period: Period) -> list[date]:
    return [period.start + timedelta(days=offset) for offset in range(period.days)]


def _about(shop: Shop, period: Period | None = None) -> dict:
    """What every answer about a shop starts with."""
    about = {"currency_code": shop.currency_code, "as_of_date": shop.as_of_date}
    if period is not None:
        about["period"] = {"start": period.start, "end": period.end, "days": period.days}
    return about


def shops(rows: list[dict]) -> dict:
    return {"shops": rows}


def overview(row: dict, data_start_date: date) -> dict:
    shop_columns = ("shop_id", "shop_name", "market_code", "currency_code", "shop_type", "status", "joined_date",
                    "rating_average", "rating_count", "follower_count", "active_products")
    as_of = row["as_of_date"]

    def tile(name: str, compared_with: str, days: int, now: str, before: str) -> dict:
        # The period before starts 2 x days - 1 days back. When the data
        # does not reach that far its sums are too small, and a change
        # worked out from them would be a rise that never happened.
        covered = as_of - timedelta(days=2 * days - 1) >= data_start_date

        def compared(measure: str) -> dict:
            value, previous = row[f"{measure}_{now}"], row[f"{measure}_{before}"]
            return {"value": value, "previous": previous if covered else None,
                    "change": _change(value, previous) if covered else None}

        return {"period": name, "compared_with": compared_with, "sales": compared("sales"),
                "orders": compared("orders")}

    return {
        "shop": {column: row[column] for column in shop_columns},
        "as_of_date": as_of,
        "refreshed_at": row["refreshed_at"],
        "tiles": [
            tile("today", "yesterday", 1, "today", "yesterday"),
            tile("last_7_days", "previous_7_days", 7, "7d", "prev_7d"),
            tile("last_30_days", "previous_30_days", 30, "30d", "prev_30d"),
        ],
        "visits_30d": row["visitors_30d"],
        "wallet_balance": row["wallet_balance"],
        "escrow_pending_amount": row["escrow_pending_amount"],
        "ad_credit_balance": row["ad_credit_balance"],
        "penalty_points_quarter": row["penalty_points_quarter"],
    }


def sales(shop: Shop, period: Period, rows: list[dict]) -> dict:
    by_date = {row["order_date"]: row for row in rows}
    current = [row for day, row in by_date.items() if day >= period.start]
    previous = [row for day, row in by_date.items() if day < period.start]

    def totals(days: list[dict]) -> dict:
        amount, orders = _total(days, "sales_amount"), _total(days, "orders")
        return {
            "sales_amount": amount,
            "orders": orders,
            "units_sold": _total(days, "units_sold"),
            "average_order_value": round(float(amount) / orders, 2) if orders else None,
        }

    now, before = totals(current), totals(previous)
    earlier = period.before()
    # See overview(): no change is given against a period the data does not cover.
    covered = period.days > 0 and earlier.start >= shop.data_start_date
    additive = ("new_buyers", "cancelled_orders", "cancelled_amount", "completed_orders", "shop_voucher_amount",
                "refund_amount")
    series_columns = ("sales_amount", "orders", "units_sold", "buyers", "new_buyers", "cancelled_orders")
    return _about(shop, period) | {
        "totals": now | {column: _total(current, column) for column in additive},
        "previous": {"start": earlier.start, "end": earlier.end, "covered": covered} | before,
        "change": {measure: _change(now[measure], before[measure]) if covered else None for measure in now},
        # A day without orders has no row in the table; the series has a
        # zero for it, so a chart of it has no gaps.
        "series": [
            {"date": day} | {column: (by_date[day][column] if day in by_date else 0) for column in series_columns}
            for day in _days(period)
        ],
    }


def top_products(shop: Shop, period: Period, rows: list[dict]) -> dict:
    return _about(shop, period) | {"products": rows}


def traffic(shop: Shop, period: Period, row: dict) -> dict:
    totals = {column: value or 0 for column, value in row.items()}
    return _about(shop, period) | {
        "totals": totals,
        "rates": {
            "visit_to_cart": _ratio(totals["add_to_carts"], totals["visits"]),
            "cart_to_order": _ratio(totals["orders"], totals["add_to_carts"]),
            "visit_to_order": _ratio(totals["orders"], totals["visits"]),
        },
    }


def _ad_figures(rows: list[dict]) -> dict:
    counts = ("impressions", "clicks", "spend", "orders", "items_sold", "sales_amount")
    figures = {column: _total(rows, column) for column in counts}
    spend = float(figures["spend"])
    return figures | {
        "click_through_rate": _ratio(figures["clicks"], figures["impressions"]),
        "cost_per_click": round(spend / figures["clicks"], 2) if figures["clicks"] else None,
        "return_on_ad_spend": round(float(figures["sales_amount"]) / spend, 2) if spend else None,
    }


def ads(shop: Shop, period: Period, rows: list[dict]) -> dict:
    return _about(shop, period) | {
        "totals": _ad_figures(rows),
        "campaigns": [{"campaign_type": row["campaign_type"]} | _ad_figures([row]) for row in rows],
    }


def operations(shop: Shop, period: Period, row: dict) -> dict:
    metrics = []
    for key, numerator, denominator, good_when, target in OPERATION_TARGETS:
        value = _ratio(row[numerator], row[denominator])
        if value is None:
            on_target = None
        else:
            on_target = value < target if good_when == "below" else value > target
        metrics.append({"key": key, "value": value, "target": target, "good_when": good_when,
                        "on_target": on_target, "count": row[numerator] or 0, "out_of": row[denominator] or 0})
    shipped, answered = row["orders_shipped"], row["chats_answered"]
    return _about(shop, period) | {
        "metrics": metrics,
        "average_hours_to_ship": round(float(row["hours_to_ship_total"] or 0) / shipped, 1) if shipped else None,
        "average_first_response_minutes":
            round(float(row["response_minutes_total"] or 0) / answered, 1) if answered else None,
        "returns_requested": row["returns_requested"] or 0,
    }


def stock_alerts(shop: Shop, rows: list[dict]) -> dict:
    columns = ("variant_id", "product_id", "product_title", "variant_name", "sku", "quantity_on_hand",
               "reorder_point", "units_sold_30d", "days_of_cover", "alert_level")
    alerts = rows[0]["alerts_total"] if rows else 0
    out_of_stock = rows[0]["out_of_stock_total"] if rows else 0
    return _about(shop) | {
        "totals": {"alerts": alerts, "out_of_stock": out_of_stock, "low_stock": alerts - out_of_stock},
        "alerts": [{column: row[column] for column in columns} for row in rows],
    }


def wallet(shop: Shop, period: Period, rows: list[dict]) -> dict:
    parts = ("order_income", "withdrawals", "ad_top_ups", "penalties", "adjustments", "net_change")
    by_date = {row["activity_date"]: row for row in rows}
    movements = []
    for day in _days(period):
        row = by_date.get(day)
        # The table has a row only for a day on which money moved. The other
        # days are zeros here; their closing balance is not in the table.
        movements.append({"date": day} | {part: (row[part] if row else 0) for part in parts}
                         | {"closing_balance": row["closing_balance"] if row else None})
    return _about(shop, period) | {
        "totals": {part: _total(rows, part) for part in parts},
        "movements": movements,
    }


def ratings(shop: Shop, rows: list[dict]) -> dict:
    names = ((5, "five_star"), (4, "four_star"), (3, "three_star"), (2, "two_star"), (1, "one_star"))
    stars = [{"stars": value, "count": rows[0][column] if rows else 0} for value, column in names]
    rated = sum(star["count"] for star in stars)
    columns = ("product_id", "product_title", "rating_average", "rating_count", "replied_count")
    return _about(shop) | {
        # Worked out from the star counts, so the figure and the bars under
        # it always agree.
        "rating_average": round(sum(star["stars"] * star["count"] for star in stars) / rated, 2) if rated else None,
        "rating_count": rated,
        "stars": stars,
        "rated_products": rows[0]["rated_products"] if rows else 0,
        "reply_rate": _ratio(rows[0]["replied_total"], rated) if rows else None,
        "lowest_rated_products": [{column: row[column] for column in columns} for row in rows],
    }


def buyer_monthly_spend(buyer: dict, rows: list[dict]) -> dict:
    months = [{"month": row["order_month"], "orders": row["orders"], "spent": row["spent"], "saved": row["saved"]}
              for row in rows]
    # The statement returns the newest months first, to cut the list at the
    # newest; a chart wants them oldest first.
    return {"currency_code": buyer["currency_code"], "months": months[::-1]}


def buyer_categories(buyer: dict, rows: list[dict]) -> dict:
    return {"currency_code": buyer["currency_code"], "categories": rows}
