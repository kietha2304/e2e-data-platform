"""Creates the stand-in for the serving tables, for developing the app.

The real tables are Iceberg tables in lakehouse.serving, built by dbt. Until
they exist, this script makes a native StarRocks database with the same table
names, columns and types and fills it with generated data, so the app and the
load test have something to read. Point the app at it with
INSIGHTS_TABLES=insights_dev.

The data is built from the bottom up: product activity per day first, then the
shop's daily tables as sums of it, then shop_overview as sums of those. That
keeps the numbers on one dashboard consistent with each other, which a table
of independent random numbers would not be.

It is deterministic for a given --seed and --as-of, except refreshed_at.

Run it inside the app's image (it needs only the MySQL driver):

    python -m dev.create_stand_in

It logs in as root (STARROCKS_ROOT_PASSWORD) because it creates a database,
and grants SELECT on it to the app's read-only user (STARROCKS_EXTERNAL_USER).
Running it again drops and rebuilds every table.
"""

import argparse
import asyncio
import math
import os
import random
import re
import time
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone

import asyncmy

# The column lists follow the contract (serving-contract.md) to the letter.
# TIMESTAMP is DATETIME in StarRocks; STRING, DECIMAL, INT, BIGINT and DATE
# are the same in both.
TABLES = {
    "data_status": (
        "market_code STRING NOT NULL, as_of_date DATE, data_start_date DATE, refreshed_at DATETIME",
        "market_code",
    ),
    "shop_overview": (
        "shop_id BIGINT NOT NULL, shop_name STRING, market_code STRING, currency_code STRING, shop_type STRING, "
        "status STRING, joined_date DATE, rating_average DECIMAL(3, 2) NULL, rating_count INT, follower_count INT, "
        "active_products INT, wallet_balance DECIMAL(16, 2), escrow_pending_amount DECIMAL(16, 2), "
        "ad_credit_balance DECIMAL(16, 2), penalty_points_quarter INT, sales_today DECIMAL(16, 2), orders_today INT, "
        "sales_yesterday DECIMAL(16, 2), orders_yesterday INT, sales_7d DECIMAL(16, 2), orders_7d INT, "
        "sales_prev_7d DECIMAL(16, 2), orders_prev_7d INT, sales_30d DECIMAL(16, 2), orders_30d INT, "
        "sales_prev_30d DECIMAL(16, 2), orders_prev_30d INT, visitors_30d BIGINT, "
        "conversion_rate_30d DECIMAL(8, 4) NULL, "
        "as_of_date DATE, refreshed_at DATETIME",
        "shop_id",
    ),
    "shop_sales_daily": (
        "shop_id BIGINT NOT NULL, order_date DATE NOT NULL, orders INT, buyers INT, new_buyers INT, units_sold INT, "
        "sales_amount DECIMAL(16, 2), cancelled_orders INT, cancelled_amount DECIMAL(16, 2), completed_orders INT, "
        "shop_voucher_amount DECIMAL(16, 2), refund_amount DECIMAL(16, 2), average_order_value DECIMAL(16, 2) NULL",
        "shop_id, order_date",
    ),
    "shop_product_daily": (
        "shop_id BIGINT NOT NULL, product_id BIGINT NOT NULL, activity_date DATE NOT NULL, product_title STRING, "
        "units_sold INT, sales_amount DECIMAL(16, 2), orders INT, page_views INT, unique_visitors INT, "
        "add_to_carts INT",
        "shop_id, product_id, activity_date",
    ),
    "shop_traffic_daily": (
        "shop_id BIGINT NOT NULL, traffic_date DATE NOT NULL, impressions BIGINT, page_views BIGINT, "
        "unique_visitors BIGINT, add_to_carts BIGINT, orders INT, buyers INT, conversion_rate DECIMAL(8, 4) NULL",
        "shop_id, traffic_date",
    ),
    "shop_ads_daily": (
        "shop_id BIGINT NOT NULL, stat_date DATE NOT NULL, campaign_type STRING, impressions BIGINT, clicks BIGINT, "
        "spend DECIMAL(16, 2), orders INT, items_sold INT, sales_amount DECIMAL(16, 2), "
        "click_through_rate DECIMAL(8, 4) NULL, cost_per_click DECIMAL(16, 2) NULL, "
        "return_on_ad_spend DECIMAL(10, 2) NULL",
        "shop_id, stat_date",
    ),
    "shop_operations_daily": (
        "shop_id BIGINT NOT NULL, activity_date DATE NOT NULL, orders_shipped INT, late_shipments INT, "
        "late_shipment_rate DECIMAL(8, 4) NULL, average_hours_to_ship DECIMAL(8, 1) NULL, orders_placed INT, "
        "cancelled_by_seller INT, non_fulfilment_rate DECIMAL(8, 4) NULL, chats INT, chats_answered INT, "
        "chat_response_rate DECIMAL(8, 4) NULL, average_first_response_minutes DECIMAL(8, 1) NULL, "
        "returns_requested INT",
        "shop_id, activity_date",
    ),
    "shop_stock_alerts": (
        "shop_id BIGINT NOT NULL, variant_id BIGINT NOT NULL, product_id BIGINT, product_title STRING, "
        "variant_name STRING, sku STRING, quantity_on_hand INT, reorder_point INT, units_sold_30d INT, "
        "days_of_cover DECIMAL(8, 1) NULL, alert_level STRING",
        "shop_id, variant_id",
    ),
    "shop_wallet_daily": (
        "shop_id BIGINT NOT NULL, activity_date DATE NOT NULL, order_income DECIMAL(16, 2), "
        "withdrawals DECIMAL(16, 2), ad_top_ups DECIMAL(16, 2), penalties DECIMAL(16, 2), "
        "adjustments DECIMAL(16, 2), net_change DECIMAL(16, 2), closing_balance DECIMAL(16, 2)",
        "shop_id, activity_date",
    ),
    "shop_ratings": (
        "shop_id BIGINT NOT NULL, product_id BIGINT NOT NULL, product_title STRING, rating_count INT, "
        "rating_average DECIMAL(3, 2), five_star INT, four_star INT, three_star INT, two_star INT, one_star INT, "
        "replied_count INT",
        "shop_id, product_id",
    ),
    "buyer_overview": (
        "user_id BIGINT NOT NULL, market_code STRING, currency_code STRING, member_since DATE, orders INT, "
        "completed_orders INT, total_spent DECIMAL(16, 2), total_saved DECIMAL(16, 2), coin_balance INT, "
        "favourite_category STRING NULL, last_order_date DATE",
        "user_id",
    ),
    "buyer_monthly_spend": (
        "user_id BIGINT NOT NULL, order_month DATE NOT NULL, orders INT, spent DECIMAL(16, 2), "
        "saved DECIMAL(16, 2)",
        "user_id, order_month",
    ),
    "buyer_category_spend": (
        "user_id BIGINT NOT NULL, category_name STRING, orders INT, units INT, spent DECIMAL(16, 2)",
        "user_id",
    ),
}

# One INSERT carries this many rows. Each INSERT is a transaction in
# StarRocks, so few large ones load faster than many small ones; it refuses
# more than 10,000 rows in one statement.
ROWS_PER_INSERT = 5000


@dataclass(frozen=True)
class Market:
    code: str
    currency: str
    share_of_shops: float
    # What an ordinary item costs, in the market's currency. Everything else
    # that is money scales from it.
    typical_price: float
    # The step prices are rounded to: nobody lists an item at 118,734 rupiah.
    price_step: float
    decimals: int
    # The markets are in two time zones. For an hour a day the western ones
    # are still on yesterday, and the stand-in is built as if in that hour,
    # so that "today" differs between markets and the app has to get it
    # from data_status per market.
    days_behind: int
    shop_names: tuple[str, ...]

    def price(self, amount: float) -> float:
        return max(self.price_step, round(amount / self.price_step) * self.price_step)

    def money(self, amount: float) -> float:
        return round(amount, self.decimals)


MARKETS = (
    Market("ID", "IDR", 0.30, 120_000, 500, 0, 1, (
        "Maju Jaya", "Sinar Abadi", "Berkah", "Nusantara", "Cahaya", "Mitra", "Bintang", "Garuda", "Anugerah",
        "Sumber Rejeki")),
    Market("VN", "VND", 0.22, 180_000, 1000, 0, 1, (
        "Sài Gòn", "Hà Nội", "Minh Anh", "Thành Đạt", "Phương Nam", "Hoàng Gia", "An Phát", "Kim Long",
        "Tân Việt", "Đại Phát")),
    Market("TH", "THB", 0.16, 280, 1, 2, 1, (
        "Bangkok", "Siam", "Chiang Mai", "Sawasdee", "Lanna", "Chao Phraya", "Sukhumvit", "Baan Thai", "Isan",
        "Thai Smile")),
    Market("PH", "PHP", 0.14, 450, 1, 2, 0, (
        "Manila", "Cebu", "Pinoy", "Maharlika", "Bayanihan", "Davao", "Luzon", "Mabuhay", "Kabayan", "Tala")),
    Market("MY", "MYR", 0.11, 35, 0.1, 2, 0, (
        "KL", "Penang", "Borneo", "Selangor", "Merdeka", "Johor", "Melaka", "Warisan", "Seri", "Nusa")),
    Market("SG", "SGD", 0.07, 14, 0.1, 2, 0, (
        "Lion City", "Merlion", "Orchard", "Marina", "Raffles", "Tampines", "Jurong", "Katong", "Bugis",
        "Tiong Bahru")),
)


@dataclass(frozen=True)
class Category:
    name: str
    # How its prices compare with the market's typical price.
    price_factor: float
    shop_words: tuple[str, ...]
    products: tuple[str, ...]
    variants: tuple[str, ...]


CATEGORIES = (
    Category("Fashion", 1.0, ("Fashion", "Apparel", "Style"), (
        "Oversized T-Shirt", "Linen Shirt", "Slim Fit Jeans", "Pleated Skirt", "Zip Hoodie", "Canvas Sneakers",
        "Tote Bag", "Chiffon Scarf", "Polo Shirt", "Cargo Pants", "Maxi Dress", "Bucket Hat"),
        ("Black / M", "Black / L", "White / M", "Navy / L", "Beige / S", "Olive / XL")),
    Category("Electronics", 2.4, ("Gadget", "Tech", "Electronics"), (
        "Wireless Earbuds", "Power Bank 10000mAh", "USB-C Fast Charger", "Bluetooth Speaker", "Phone Case",
        "Smart Watch", "Mechanical Keyboard", "Gaming Mouse", "LED Ring Light", "Screen Protector",
        "HDMI Cable 2m", "Webcam 1080p"),
        ("Black", "White", "Blue", "64GB", "128GB", "Type-C")),
    Category("Home & Living", 1.3, ("Home", "Living"), (
        "Storage Box Set", "Bamboo Cutting Board", "Non-Stick Frying Pan", "Bed Sheet Set", "Scented Candle",
        "LED Desk Lamp", "Shoe Rack", "Blackout Curtain", "Memory Foam Pillow", "Wall Clock",
        "Glass Food Container", "Laundry Basket"),
        ("Small", "Medium", "Large", "Grey", "Cream", "Set of 3")),
    Category("Health & Beauty", 0.9, ("Beauty", "Skincare", "Glow"), (
        "Vitamin C Serum", "Sunscreen SPF50", "Gentle Facial Cleanser", "Matte Lip Tint", "Sheet Mask 10 Pack",
        "Hair Growth Tonic", "Body Lotion", "Micellar Water", "Niacinamide Toner", "Collagen Drink",
        "Aloe Vera Gel", "Eyebrow Pencil"),
        ("30 ml", "50 ml", "100 ml", "Shade 01", "Shade 02", "Twin Pack")),
    Category("Mother & Baby", 1.1, ("Baby", "Kids", "Little"), (
        "Baby Wipes 80 Sheets", "Diaper Pants", "Silicone Bib", "Baby Bottle 240ml", "Muslin Swaddle",
        "Kids Water Bottle", "Teether Toy", "Baby Carrier", "Play Mat", "Baby Romper", "Nursing Pillow",
        "Stroller Fan"),
        ("Newborn", "S", "M", "L", "Pink", "Blue")),
    Category("Groceries", 0.4, ("Grocer", "Snacks", "Pantry"), (
        "Instant Noodles 5 Pack", "Jasmine Rice 5kg", "Roasted Cashews", "Drip Coffee Bags", "Green Tea 25 Bags",
        "Chili Sauce", "Dried Mango", "Cooking Oil 2L", "Oat Milk", "Seaweed Snack", "Dark Chocolate Bar",
        "Coconut Sugar"),
        ("Single", "Pack of 3", "Pack of 6", "Carton", "Spicy", "Original")),
    Category("Sports & Outdoors", 1.4, ("Sports", "Outdoor", "Active"), (
        "Yoga Mat 6mm", "Running Shorts", "Resistance Band Set", "Insulated Bottle 1L", "Badminton Racket",
        "Cycling Gloves", "Camping Lantern", "Dry Bag 20L", "Jump Rope", "Football Jersey", "Swim Goggles",
        "Trekking Pole"),
        ("S", "M", "L", "Black", "Red", "Blue")),
    Category("Toys & Hobbies", 1.0, ("Toys", "Hobby", "Play"), (
        "Building Blocks 500 pcs", "Puzzle 1000 Pieces", "RC Car", "Plush Bear", "Acrylic Paint Set",
        "Card Game", "Model Kit", "Kinetic Sand", "Yo-Yo", "Diecast Car", "Sticker Book", "Slime Kit"),
        ("Standard", "Deluxe", "Blue", "Pink", "Starter", "Collector")),
    Category("Automotive", 1.6, ("Auto", "Moto", "Garage"), (
        "Motorcycle Phone Holder", "Car Vacuum Cleaner", "Microfibre Cloth 5 Pack", "Helmet Visor",
        "Dash Camera", "Seat Cover Set", "Tyre Inflator", "LED Headlight Bulb", "Engine Oil 1L",
        "Car Air Freshener", "Rain Cover", "Jump Starter"),
        ("Universal", "Black", "Grey", "Pair", "Front", "Rear")),
    Category("Books & Stationery", 0.6, ("Books", "Stationery", "Paper"), (
        "Dotted Notebook A5", "Gel Pen 12 Pack", "Weekly Planner", "Highlighter Set", "Sticky Notes",
        "Sketchbook", "Desk Organiser", "Fountain Pen", "Washi Tape Set", "Exam Workbook", "Bookmark Set",
        "Pencil Case"),
        ("A5", "A4", "Black", "Pastel", "Set of 5", "Refill")),
)

PRODUCT_LABELS = ("", "", "Premium ", "Original ", "Basic ", "New ")
STORE_WORDS = ("Store", "Shop", "Outlet", "Mart", "Hub", "Corner", "House")
VISITS_BY_SHOP_TYPE = {"standard": 1.0, "preferred": 3.0, "mall": 8.0}
CAMPAIGN_TYPES = ("search", "discovery", "shop")
# Part of the order value that reaches the seller after commission and fees.
SELLER_SHARE = 0.9
# Days the marketplace holds an order's money before releasing it.
ESCROW_DAYS = 5


class Sampler(random.Random):
    """random.Random plus the two count distributions the generator needs."""

    def poisson(self, mean: float) -> int:
        if mean <= 0:
            return 0
        if mean > 30:
            return max(0, round(self.gauss(mean, math.sqrt(mean))))
        limit, count, product = math.exp(-mean), 0, self.random()
        while product > limit:
            count += 1
            product *= self.random()
        return count

    def binomial(self, trials: int, chance: float) -> int:
        if trials <= 0 or chance <= 0:
            return 0
        if chance >= 1:
            return trials
        if trials > 25:
            mean = trials * chance
            spread = math.sqrt(mean * (1 - chance))
            return min(trials, max(0, round(self.gauss(mean, spread))))
        return sum(1 for _ in range(trials) if self.random() < chance)

    def grade(self, good: tuple[float, float], fair: tuple[float, float], poor: tuple[float, float]) -> float:
        """A rate for one shop: most shops are good, a tenth each are fair and poor."""
        low, high = self.choices((good, fair, poor), (0.8, 0.1, 0.1))[0]
        return self.uniform(low, high)


@dataclass(frozen=True)
class Day:
    index: int
    date: date
    # How busy the marketplace is on this day compared with an ordinary one:
    # weekends, pay days and the double-date sales (9.9, 10.10, 11.11).
    lift: float
    discount: float


def build_calendar(as_of: date, days: int) -> list[Day]:
    calendar = []
    for index in range(days):
        day = as_of - timedelta(days=days - 1 - index)
        lift, discount = 1.0, 0.0
        if day.weekday() >= 5:
            lift *= 1.15
        if day.day in (15, 25):
            lift *= 1.3
        if day.day == day.month:
            lift, discount = lift * 2.8, 0.12
        calendar.append(Day(index, day, lift, discount))
    return calendar


@dataclass
class Product:
    product_id: int
    title: str
    price: float
    share_of_visits: float
    cart_rate: float
    checkout_rate: float
    units_total: int = 0
    units_30d: int = 0


def make_products(rng: Sampler, market: Market, category: Category, count: int, first_id: int) -> list[Product]:
    titles: list[str] = []
    while len(titles) < count:
        title = (rng.choice(PRODUCT_LABELS) + rng.choice(category.products)
                 + rng.choice(("", "", " V2", " Pro", " Lite", " Bundle")))
        if title not in titles:
            titles.append(title)
    # A few products take most of the visits, as in any real shop.
    weights = [1 / (rank ** 0.9) for rank in range(1, count + 1)]
    total_weight = sum(weights)
    products = []
    for offset, (title, weight) in enumerate(zip(titles, weights)):
        price = market.price(market.typical_price * category.price_factor * rng.lognormvariate(0, 0.6))
        products.append(Product(first_id + offset, title, price, weight / total_weight,
                                rng.uniform(0.05, 0.16), rng.uniform(0.2, 0.45)))
    return products


class Generator:
    """Builds every table's rows, one shop (or buyer) at a time, and hands them to emit()."""

    def __init__(self, rng: Sampler, emit, as_of: date, days: int):
        self.rng = rng
        self.emit = emit
        # One calendar per time zone: the same number of days, ending on
        # that zone's "today".
        self.calendars = {behind: build_calendar(as_of - timedelta(days=behind), days) for behind in (0, 1)}
        self.refreshed_at = datetime.now(timezone.utc).replace(microsecond=0, tzinfo=None)
        self.next_product_id = 500_001
        self.shop_names_used: dict[str, int] = {}

    def shop_name(self, market: Market, category: Category, shop_type: str) -> str:
        rng = self.rng
        ending = "Official Store" if shop_type == "mall" else rng.choice(STORE_WORDS)
        name = f"{rng.choice(market.shop_names)} {rng.choice(category.shop_words)} {ending}"
        seen = self.shop_names_used.get(name, 0) + 1
        self.shop_names_used[name] = seen
        return name if seen == 1 else f"{name} {seen}"

    def shop(self, shop_id: int) -> None:
        rng, emit = self.rng, self.emit
        market = rng.choices(MARKETS, [m.share_of_shops for m in MARKETS])[0]
        calendar = self.calendars[market.days_behind]
        as_of = calendar[-1].date
        days = len(calendar)
        category = rng.choice(CATEGORIES)
        shop_type = rng.choices(("standard", "preferred", "mall"), (0.78, 0.16, 0.06))[0]
        status = rng.choices(("active", "vacation", "restricted"), (0.93, 0.05, 0.02))[0]

        # Shop sizes follow a long tail: the median shop gets about sixty
        # visits a day, the largest get thousands.
        daily_visits = math.exp(rng.gauss(math.log(60), 1.3)) * VISITS_BY_SHOP_TYPE[shop_type]
        growth_per_day = rng.gauss(0.001, 0.004)

        # Most shops are older than the history. Some opened during it, some
        # stopped selling during it, and a few opened today and have nothing:
        # the dashboard has to cope with all of them.
        first_day, last_day = 0, days - 1
        history = rng.random()
        if history < 0.01:
            first_day = days
            joined = as_of
        elif history < 0.09:
            first_day = rng.randrange(days // 10, days - 5)
            joined = calendar[first_day].date
        else:
            joined = calendar[0].date - timedelta(days=rng.randrange(30, 2400))
            if history < 0.12:
                last_day = days - 1 - rng.randrange(days // 4, days * 2 // 3)

        product_count = min(60, max(3, round(3 + math.sqrt(daily_visits) * rng.uniform(0.8, 2.0))))
        products = make_products(rng, market, category, product_count, self.next_product_id)
        self.next_product_id += product_count

        late_chance = rng.grade((0.01, 0.06), (0.07, 0.10), (0.11, 0.24))
        seller_cancel_chance = rng.grade((0.003, 0.025), (0.03, 0.05), (0.055, 0.11))
        chat_answer_chance = rng.grade((0.88, 0.99), (0.78, 0.86), (0.5, 0.76))
        buyer_cancel_chance = rng.uniform(0.015, 0.05)
        hours_to_ship = rng.uniform(10, 30) + 60 * late_chance
        response_minutes = rng.uniform(2, 40)
        chat_rate = rng.uniform(0.01, 0.04)
        voucher_rate = 0 if rng.random() < 0.4 else rng.uniform(0.01, 0.06)
        new_buyer_chance = rng.uniform(0.35, 0.7)

        has_ads = rng.random() < 0.62
        campaigns = rng.sample(CAMPAIGN_TYPES, rng.choice((1, 2, 2, 3))) if has_ads else []
        ads_first_day = first_day if rng.random() < 0.7 else rng.randrange(first_day, max(first_day + 1, days))
        ad_click_share = rng.uniform(0.08, 0.3)
        ad_click_rate = rng.uniform(0.01, 0.05)
        ad_order_chance = rng.uniform(0.02, 0.08)
        cost_per_click = max(10 ** -market.decimals,
                             market.money(market.typical_price * rng.uniform(0.008, 0.025)))

        sales_by_day = [0.0] * days
        orders_by_day = [0] * days
        visitors_by_day = [0] * days
        ad_spend_by_day = [0.0] * days
        shipped_tomorrow = 0

        for day in calendar[first_day:last_day + 1]:
            lift = day.lift * math.exp(growth_per_day * day.index) * rng.lognormvariate(0, 0.15)
            product_visits = page_views = carts = orders = units = 0
            sales = 0.0
            for product in products:
                visits = rng.poisson(daily_visits * product.share_of_visits * lift)
                if visits == 0:
                    continue
                views = visits + rng.poisson(visits * 0.4)
                product_carts = rng.binomial(visits, product.cart_rate)
                product_orders = rng.binomial(product_carts, product.checkout_rate)
                product_units = product_orders + rng.binomial(product_orders, 0.15)
                product_sales = market.money(product_units * product.price * (1 - day.discount))
                emit("shop_product_daily", (shop_id, product.product_id, day.date, product.title, product_units,
                                            product_sales, product_orders, views, visits, product_carts))
                product.units_total += product_units
                if day.index >= days - 30:
                    product.units_30d += product_units
                product_visits += visits
                page_views += views
                carts += product_carts
                orders += product_orders
                units += product_units
                sales += product_sales

            buyers = orders - rng.binomial(orders, 0.04)
            # Orders, units, buyers and sales are what was not cancelled.
            # The cancelled orders come on top and are counted only as such.
            cancelled_by_seller = rng.binomial(orders, seller_cancel_chance)
            cancelled = cancelled_by_seller + rng.binomial(orders, buyer_cancel_chance)
            placed = orders + cancelled
            order_value = sales / orders if orders else 0.0
            if orders:
                # Orders from the last few days are still on their way.
                age = days - 1 - day.index
                completed = rng.binomial(orders, min(1.0, age / 7) * 0.98)
                emit("shop_sales_daily", (
                    shop_id, day.date, orders, buyers, rng.binomial(buyers, new_buyer_chance), units,
                    market.money(sales), cancelled, market.money(cancelled * order_value), completed,
                    market.money(sales * voucher_rate),
                    market.money(sales * rng.uniform(0, 0.03)) if rng.random() < 0.3 else 0,
                    market.money(order_value)))

            # Visitors are the products' daily visitors added up, as in the contract.
            visitors = product_visits
            if page_views:
                page_views += rng.poisson(visitors * 0.3)
                emit("shop_traffic_daily", (
                    shop_id, day.date, round(page_views * rng.uniform(6, 18)), page_views, visitors, carts,
                    orders, buyers, round(orders / visitors, 4) if visitors else None))

            if campaigns and day.index >= ads_first_day:
                orders_left = orders
                for campaign in campaigns:
                    clicks = rng.binomial(visitors, ad_click_share / len(campaigns))
                    impressions = clicks + rng.poisson(clicks / ad_click_rate)
                    if impressions == 0:
                        continue
                    ad_orders = min(orders_left, rng.binomial(clicks, ad_order_chance))
                    orders_left -= ad_orders
                    items = ad_orders + rng.binomial(ad_orders, 0.2)
                    spend = market.money(clicks * cost_per_click * rng.uniform(0.9, 1.1))
                    ad_sales = market.money(items * (sales / units if units else 0))
                    ad_spend_by_day[day.index] += spend
                    emit("shop_ads_daily", (
                        shop_id, day.date, campaign, impressions, clicks, spend, ad_orders, items, ad_sales,
                        round(clicks / impressions, 4),
                        market.money(spend / clicks) if clicks else None,
                        round(ad_sales / spend, 2) if spend else None))

            shipped, shipped_tomorrow = shipped_tomorrow, orders
            chats = rng.poisson(visitors * chat_rate)
            if shipped or placed or chats:
                late = rng.binomial(shipped, late_chance)
                answered = rng.binomial(chats, chat_answer_chance)
                emit("shop_operations_daily", (
                    shop_id, day.date, shipped, late,
                    round(late / shipped, 4) if shipped else None,
                    round(max(1.0, rng.gauss(hours_to_ship, 3)), 1) if shipped else None,
                    placed, cancelled_by_seller,
                    round(cancelled_by_seller / placed, 4) if placed else None,
                    chats, answered,
                    round(answered / chats, 4) if chats else None,
                    round(max(0.5, rng.gauss(response_minutes, response_minutes / 4)), 1) if answered else None,
                    rng.binomial(orders, 0.015)))

            sales_by_day[day.index] = sales
            orders_by_day[day.index] = orders
            visitors_by_day[day.index] = visitors

        wallet_balance = self.wallet(shop_id, market, calendar, first_day, sales_by_day, ad_spend_by_day,
                                     penalised=late_chance > 0.1 or seller_cancel_chance > 0.05)
        rating_count, rating_average = self.ratings(shop_id, products)
        opened_today = first_day == days
        if not opened_today:
            self.stock_alerts(shop_id, products, category)

        penalty_points = (2 if late_chance > 0.1 else 0) + (2 if seller_cancel_chance > 0.05 else 0) \
            + (1 if chat_answer_chance < 0.8 else 0) + (1 if rng.random() < 0.05 else 0)
        orders_30d = sum(orders_by_day[-30:])
        visitors_30d = sum(visitors_by_day[-30:])
        recent_ad_spend = sum(ad_spend_by_day[-14:])
        emit("shop_overview", (
            shop_id, self.shop_name(market, category, shop_type), market.code, market.currency, shop_type, status,
            joined, rating_average, rating_count,
            0 if opened_today else round(daily_visits * rng.uniform(5, 60)), len(products),
            wallet_balance, market.money(sum(sales_by_day[-ESCROW_DAYS:]) * SELLER_SHARE),
            market.money(recent_ad_spend * rng.uniform(0.2, 1.5)), penalty_points,
            market.money(sales_by_day[-1]), orders_by_day[-1],
            market.money(sales_by_day[-2]), orders_by_day[-2],
            market.money(sum(sales_by_day[-7:])), sum(orders_by_day[-7:]),
            market.money(sum(sales_by_day[-14:-7])), sum(orders_by_day[-14:-7]),
            market.money(sum(sales_by_day[-30:])), orders_30d,
            market.money(sum(sales_by_day[-60:-30])), sum(orders_by_day[-60:-30]), visitors_30d,
            round(orders_30d / visitors_30d, 4) if visitors_30d else None,
            as_of, self.refreshed_at))

    def status(self) -> None:
        """Emits data_status: each market's "today" and where its history starts."""
        for market in MARKETS:
            calendar = self.calendars[market.days_behind]
            self.emit("data_status", (market.code, calendar[-1].date, calendar[0].date, self.refreshed_at))

    def wallet(self, shop_id: int, market: Market, calendar: list[Day], first_day: int, sales_by_day: list[float],
               ad_spend_by_day: list[float], penalised: bool) -> float:
        """Emits the shop's wallet movements and returns the balance it ends with.

        As in the contract: income, withdrawals, top-ups and penalties are
        positive amounts, adjustments and net_change are signed.
        """
        rng = self.rng
        days = len(sales_by_day)
        typical_sales = sum(sales_by_day) / max(1, days - first_day)
        balance = market.money(typical_sales * rng.uniform(0, 4))
        withdrawal_weekday = rng.randrange(7)
        ad_spend_since_top_up = 0.0
        for day in calendar[first_day:]:
            released = day.index - ESCROW_DAYS
            income = market.money(sales_by_day[released] * SELLER_SHARE) if released >= first_day else 0
            ad_spend_since_top_up += ad_spend_by_day[day.index]
            top_up = 0
            if ad_spend_since_top_up > typical_sales * 0.3 and rng.random() < 0.3:
                top_up = market.money(min(balance + income, ad_spend_since_top_up * rng.uniform(1.0, 1.6)))
                ad_spend_since_top_up = 0.0
            available = balance + income - top_up
            penalty = 0
            if penalised and rng.random() < 0.03:
                penalty = market.money(min(available, typical_sales * 0.02))
            available -= penalty
            adjustment = 0
            if rng.random() < 0.02:
                adjustment = market.money(max(-available, typical_sales * rng.uniform(-0.05, 0.08)))
            available += adjustment
            withdrawal = 0
            if day.date.weekday() == withdrawal_weekday and available > typical_sales * 0.5:
                withdrawal = market.money(available * rng.uniform(0.6, 1.0))
            net = market.money(income - withdrawal - top_up - penalty + adjustment)
            if income or withdrawal or top_up or penalty or adjustment:
                balance = market.money(balance + net)
                self.emit("shop_wallet_daily", (shop_id, day.date, income, withdrawal, top_up, penalty, adjustment,
                                                net, balance))
        return balance

    def ratings(self, shop_id: int, products: list[Product]) -> tuple[int, float | None]:
        """Emits the ratings of each rated product and returns the shop's count and average."""
        rng = self.rng
        # A shop is consistently good or consistently mediocre.
        five_star_share = rng.betavariate(8, 2)
        low_star_chance = rng.uniform(0.1, 0.5)
        reply_chance = rng.uniform(0.1, 0.95)
        shop_count, shop_stars = 0, 0
        for product in products:
            # Ratings come from all the product's sales, not only this history.
            count = rng.binomial(round(product.units_total * rng.uniform(1, 4)), 0.25)
            if count == 0:
                continue
            five = rng.binomial(count, five_star_share)
            low = rng.binomial(count - five, low_star_chance)
            one = rng.binomial(low, 0.5)
            two = low - one
            four = rng.binomial(count - five - low, 0.7)
            three = count - five - low - four
            stars = 5 * five + 4 * four + 3 * three + 2 * two + one
            self.emit("shop_ratings", (shop_id, product.product_id, product.title, count, round(stars / count, 2),
                                       five, four, three, two, one, rng.binomial(count, reply_chance)))
            shop_count += count
            shop_stars += stars
        return shop_count, round(shop_stars / shop_count, 2) if shop_count else None

    def stock_alerts(self, shop_id: int, products: list[Product], category: Category) -> None:
        rng = self.rng
        # Three shops in ten keep everything in stock.
        if rng.random() < 0.3:
            return
        alert_count = min(len(products), 1 + rng.poisson(len(products) * 0.15))
        for product in rng.sample(products, alert_count):
            for number, variant in enumerate(rng.sample(category.variants, rng.choice((1, 1, 2))), start=1):
                units_30d = round(product.units_30d * rng.uniform(0.2, 0.6))
                reorder_point = max(3, round(units_30d / 30 * 7))
                out_of_stock = rng.random() < 0.35
                quantity = 0 if out_of_stock else rng.randint(1, reorder_point)
                self.emit("shop_stock_alerts", (
                    shop_id, product.product_id * 10 + number, product.product_id, product.title, variant,
                    f"SKU-{product.product_id}-{number:02d}", quantity, reorder_point, units_30d,
                    round(quantity / (units_30d / 30), 1) if units_30d else None,
                    "out_of_stock" if out_of_stock else "low_stock"))

    def buyer(self, user_id: int) -> None:
        rng, emit = self.rng, self.emit
        market = rng.choices(MARKETS, [m.share_of_shops for m in MARKETS])[0]
        as_of = self.calendars[market.days_behind][-1].date
        member_since = as_of - timedelta(days=rng.randrange(20, 2000))
        basket = market.typical_price * rng.lognormvariate(0.3, 0.6)
        order_chance = rng.uniform(0.15, 0.9)
        orders_per_month = rng.uniform(0.2, 3)

        orders = 0
        spent = saved = 0.0
        last_order = None
        month = as_of.replace(day=1)
        for _ in range(18):
            month_end = min(as_of, (month + timedelta(days=32)).replace(day=1) - timedelta(days=1))
            if month_end < member_since:
                break
            if rng.random() < order_chance:
                month_orders = 1 + rng.poisson(orders_per_month)
                month_spent = market.money(month_orders * basket * rng.lognormvariate(0, 0.3))
                month_saved = market.money(month_spent * rng.uniform(0, 0.15))
                emit("buyer_monthly_spend", (user_id, month, month_orders, month_spent, month_saved))
                orders += month_orders
                spent += month_spent
                saved += month_saved
                if last_order is None:
                    first_possible = max(month, member_since)
                    last_order = first_possible + timedelta(days=rng.randrange((month_end - first_possible).days + 1))
            month = (month - timedelta(days=1)).replace(day=1)
        # buyer_overview has a row only for users who have ordered.
        if orders == 0:
            return

        categories = rng.sample(CATEGORIES, min(orders, rng.randint(1, 5)))
        cuts = sorted(rng.random() for _ in categories[1:])
        shares = [high - low for low, high in zip([0.0] + cuts, cuts + [1.0])]
        orders_left, favourite, favourite_spent = orders, None, -1.0
        for position, (category, share) in enumerate(zip(categories, shares)):
            remaining = len(categories) - 1 - position
            category_orders = orders_left if remaining == 0 else max(1, min(orders_left - remaining,
                                                                             round(orders * share)))
            orders_left -= category_orders
            category_spent = market.money(spent * share)
            emit("buyer_category_spend", (user_id, category.name, category_orders,
                                          category_orders + rng.binomial(category_orders, 0.3), category_spent))
            if category_spent > favourite_spent:
                favourite, favourite_spent = category.name, category_spent
        emit("buyer_overview", (
            user_id, market.code, market.currency, member_since, orders, orders - rng.binomial(orders, 0.06),
            market.money(spent), market.money(saved), rng.randrange(0, 5000),
            None if rng.random() < 0.08 else favourite, last_order))


class Loader:
    """Collects rows per table and writes them in large INSERT statements."""

    def __init__(self, connection, database: str):
        self.connection = connection
        self.database = database
        self.pending: dict[str, list[tuple]] = {table: [] for table in TABLES}
        self.row_counts = dict.fromkeys(TABLES, 0)
        # emit() is called from plain code; the writes it sets off are awaited
        # in order by drain().
        self.full: list[str] = []

    def emit(self, table: str, row: tuple) -> None:
        rows = self.pending[table]
        rows.append(row)
        if len(rows) == ROWS_PER_INSERT:
            self.full.append(table)

    async def drain(self, everything: bool = False) -> None:
        tables = list(TABLES) if everything else self.full
        for table in tables:
            rows = self.pending[table]
            if not rows:
                continue
            placeholders = ", ".join(["%s"] * len(rows[0]))
            insert = f"INSERT INTO {self.database}.{table} VALUES ({placeholders})"
            async with self.connection.cursor() as cursor:
                # A large shop adds more than one statement's worth of
                # product rows before the next drain.
                for start in range(0, len(rows), ROWS_PER_INSERT):
                    await cursor.executemany(insert, rows[start:start + ROWS_PER_INSERT])
            self.row_counts[table] += len(rows)
            self.pending[table] = []
        self.full = []


def identifier(value: str) -> str:
    """Refuses anything that is not a plain name, because these go into SQL as they are."""
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", value):
        raise SystemExit(f"Not a plain SQL name: {value!r}")
    return value


async def main() -> None:
    parser = argparse.ArgumentParser(description="Create and fill the stand-in for the serving tables.")
    parser.add_argument("--database", default="insights_dev", type=identifier)
    parser.add_argument("--shops", default=600, type=int)
    parser.add_argument("--buyers", default=4000, type=int)
    parser.add_argument("--days", default=120, type=int, help="days of history, ending at --as-of (at least 60)")
    parser.add_argument("--as-of", default=date.today(), type=date.fromisoformat,
                        help="the newest date in the data, which the eastern markets are on (default: today)")
    parser.add_argument("--seed", default=20261128, type=int)
    options = parser.parse_args()
    if options.days < 60:
        parser.error("--days must be at least 60: shop_overview compares the last 30 days with the 30 before")

    root_password = os.environ.get("STARROCKS_ROOT_PASSWORD")
    if not root_password:
        raise SystemExit("Set STARROCKS_ROOT_PASSWORD (it is in the platform's .env).")
    app_user = identifier(os.environ.get("STARROCKS_EXTERNAL_USER", "insights_external"))
    connection = await asyncmy.connect(
        host=os.environ.get("INSIGHTS_ENGINE_HOST", "starrocks"),
        port=int(os.environ.get("INSIGHTS_ENGINE_PORT", "9030")),
        user="root", password=root_password, autocommit=True)

    database = options.database
    started = time.monotonic()
    async with connection.cursor() as cursor:
        await cursor.execute(f"CREATE DATABASE IF NOT EXISTS {database}")
        for table, (columns, sort_key) in TABLES.items():
            await cursor.execute(f"DROP TABLE IF EXISTS {database}.{table} FORCE")
            # One backend, so one replica. Rows of a shop sit together and in
            # key order, as they would in an Iceberg table sorted by its key.
            await cursor.execute(
                f"CREATE TABLE {database}.{table} ({columns}) "
                f"DUPLICATE KEY ({sort_key}) "
                f"DISTRIBUTED BY HASH ({sort_key.split(',')[0]}) BUCKETS 4 "
                f"PROPERTIES ('replication_num' = '1')")

    loader = Loader(connection, database)
    generator = Generator(Sampler(options.seed), loader.emit, options.as_of, options.days)
    generator.status()
    for shop_id in range(1001, 1001 + options.shops):
        generator.shop(shop_id)
        await loader.drain()
    for user_id in range(9_000_001, 9_000_001 + options.buyers):
        generator.buyer(user_id)
        await loader.drain()
    await loader.drain(everything=True)

    async with connection.cursor() as cursor:
        await cursor.execute(f"GRANT SELECT ON ALL TABLES IN DATABASE {database} TO USER '{app_user}'@'%'")
    await connection.ensure_closed()

    for table, count in loader.row_counts.items():
        print(f"  {table:<24}{count:>10,} rows")
    print(f"Stand-in ready in {database} as of {options.as_of} "
          f"({time.monotonic() - started:.0f} s). {app_user} can read it.")


if __name__ == "__main__":
    asyncio.run(main())
