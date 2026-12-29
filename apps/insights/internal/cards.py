"""What the internal page shows: one card per question, one statement per card.

Rules the statements keep:

- The text is fixed. Only values change: a market code and dates, which the
  API works out itself (see internal/main.py), so nothing a caller types can
  become SQL.
- One mart per card. The marts are the joined, ready-made tables.
- What can be added up is added up; a rate never is. A rate over several
  months or markets is worked out from the counts, by the page. Where a mart
  holds only an average, it comes back multiplied by what it is an average of
  (`..._weighted`), so that the page can divide by the volume.
- Different buyers and shops are added up over markets, never over days or
  months: an account belongs to one market, but the same buyer comes back.
- A sum with the same name as the mart's column is repeated in ORDER BY, because
  the name alone means the column there.
- "Sales" is the value of the goods on confirmed orders without those that
  were cancelled, in US dollars, on every card.

Values a statement can use:

  market                  the market's code, or '' for all six
  start, end              the period: the first day of its first month, and the newest day of the data
  before_start            the first day of the period of the same length that ends the day before start
  first_full_month        the first month the data covers from its first day
"""

from typing import NamedTuple

from app.queries import table


class Card(NamedTuple):
    tab: str
    mart: str
    sql: str


_IN_MARKET = "(%(market)s = '' OR market_code = %(market)s)"
_IN_MONTHS = "month_start BETWEEN %(start)s AND %(end)s"


def _card(tab: str, mart: str, sql: str) -> Card:
    # {mart} is filled in by statement(), which knows where the marts are.
    return Card(tab, mart, sql.replace("{in_market}", _IN_MARKET).replace("{in_months}", _IN_MONTHS).strip())


CARDS: dict[str, Card] = {
    # -------------------------------------------------------------- overview
    "headline": _card("overview", "commercial_kpi_daily", """
SELECT SUM(CASE WHEN date_day >= %(start)s THEN net_gmv_usd ELSE 0 END) AS sales,
SUM(CASE WHEN date_day >= %(start)s THEN orders - cancelled_orders ELSE 0 END) AS orders,
SUM(CASE WHEN date_day >= %(start)s THEN orders ELSE 0 END) AS confirmed_orders,
SUM(CASE WHEN date_day >= %(start)s THEN cancelled_orders ELSE 0 END) AS cancelled_orders,
SUM(CASE WHEN date_day >= %(start)s THEN new_buyers ELSE 0 END) AS new_buyers,
SUM(CASE WHEN date_day >= %(start)s THEN revenue_usd ELSE 0 END) AS revenue,
SUM(CASE WHEN date_day < %(start)s THEN net_gmv_usd ELSE 0 END) AS before_sales,
SUM(CASE WHEN date_day < %(start)s THEN orders - cancelled_orders ELSE 0 END) AS before_orders,
SUM(CASE WHEN date_day < %(start)s THEN orders ELSE 0 END) AS before_confirmed_orders,
SUM(CASE WHEN date_day < %(start)s THEN cancelled_orders ELSE 0 END) AS before_cancelled_orders,
SUM(CASE WHEN date_day < %(start)s THEN new_buyers ELSE 0 END) AS before_new_buyers,
SUM(CASE WHEN date_day < %(start)s THEN revenue_usd ELSE 0 END) AS before_revenue
FROM {mart}
WHERE {in_market} AND date_day BETWEEN %(before_start)s AND %(end)s"""),
    "sales_trend": _card("overview", "commercial_kpi_daily", """
SELECT date_day, SUM(net_gmv_usd) AS sales, SUM(orders - cancelled_orders) AS orders, SUM(revenue_usd) AS revenue,
MAX(CAST(is_double_day AS INT)) AS is_double_day
FROM {mart}
WHERE {in_market} AND date_day BETWEEN %(start)s AND %(end)s
GROUP BY date_day
ORDER BY date_day"""),
    # Always all six: it is what one market is compared with.
    "markets": _card("overview", "commercial_kpi_daily", """
SELECT market_code,
SUM(CASE WHEN date_day >= %(start)s THEN net_gmv_usd ELSE 0 END) AS sales,
SUM(CASE WHEN date_day < %(start)s THEN net_gmv_usd ELSE 0 END) AS before_sales,
SUM(CASE WHEN date_day >= %(start)s THEN orders - cancelled_orders ELSE 0 END) AS orders,
SUM(CASE WHEN date_day >= %(start)s THEN orders ELSE 0 END) AS confirmed_orders,
SUM(CASE WHEN date_day >= %(start)s THEN cancelled_orders ELSE 0 END) AS cancelled_orders,
SUM(CASE WHEN date_day >= %(start)s THEN cod_share * orders ELSE 0 END) AS cod_orders,
SUM(CASE WHEN date_day >= %(start)s THEN revenue_usd ELSE 0 END) AS revenue
FROM {mart}
WHERE date_day BETWEEN %(before_start)s AND %(end)s
GROUP BY market_code
ORDER BY sales DESC"""),
    "months": _card("overview", "commercial_market_summary_monthly", """
SELECT month_start, SUM(net_gmv_usd) AS sales, SUM(buyers) AS buyers, SUM(selling_shops) AS selling_shops,
SUM(new_users) AS new_users, SUM(new_shops) AS new_shops, SUM(revenue_usd) AS revenue
FROM {mart}
WHERE {in_market} AND month_start >= %(first_full_month)s
GROUP BY month_start
ORDER BY month_start DESC
LIMIT 13"""),
    # ------------------------------------------------------------ commercial
    "order_funnel": _card("commercial", "commercial_order_funnel_daily", """
SELECT SUM(orders_placed) AS placed, SUM(orders_confirmed) AS confirmed, SUM(orders_shipped) AS shipped,
SUM(orders_delivered) AS delivered, SUM(orders_completed) AS completed, SUM(orders_cancelled) AS cancelled,
SUM(average_hours_to_ship * orders_shipped) AS hours_to_ship_weighted,
SUM(average_hours_to_deliver * orders_delivered) AS hours_to_deliver_weighted,
SUM(average_hours_to_complete * orders_completed) AS hours_to_complete_weighted
FROM {mart}
WHERE {in_market} AND order_date BETWEEN %(start)s AND %(end)s"""),
    "traffic_funnel": _card("commercial", "commercial_traffic_funnel_daily", """
SELECT level1_category_name AS category, SUM(impressions) AS impressions, SUM(page_views) AS page_views,
SUM(unique_visitors) AS visitors, SUM(add_to_carts) AS add_to_carts, SUM(orders) AS orders
FROM {mart}
WHERE {in_market} AND activity_date BETWEEN %(start)s AND %(end)s
GROUP BY level1_category_name
ORDER BY SUM(page_views) DESC"""),
    "categories": _card("commercial", "commercial_category_performance", """
SELECT level1_category_name AS category, SUM(gmv_usd) AS sales, SUM(units_sold) AS units,
SUM(return_rate * units_sold) AS returned_units, SUM(ad_attributed_share * gmv_usd) AS ad_sales
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY level1_category_name
ORDER BY sales DESC"""),
    "brands": _card("commercial", "commercial_brand_performance", """
SELECT brand_name, MAX(CAST(is_authorised_brand AS INT)) AS is_authorised, SUM(gmv_usd) AS sales,
SUM(units_sold) AS units
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY brand_id, brand_name
ORDER BY sales DESC, brand_id
LIMIT 10"""),
    "products": _card("commercial", "commercial_product_performance", """
SELECT product_id, product_title, market_code, level1_category_name AS category, sales_usd_30d AS sales,
units_sold_30d AS units, conversion_rate_30d AS conversion_rate, return_rate_90d AS return_rate, rating_average,
rating_count
FROM {mart}
WHERE {in_market}
ORDER BY sales_usd_30d DESC, product_id
LIMIT 10"""),
    "cancellations": _card("commercial", "commercial_cancellation_analysis", """
SELECT cancelled_by, cancel_reason, SUM(cancelled_orders) AS orders, SUM(lost_gmv_usd) AS lost_sales
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY cancelled_by, cancel_reason
ORDER BY orders DESC"""),
    "searches": _card("commercial", "commercial_search_trends_weekly", """
SELECT keyword, SUM(searches) AS searches, SUM(result_clicks) AS result_clicks
FROM {mart}
WHERE {in_market} AND week_start BETWEEN %(start)s AND %(end)s
GROUP BY keyword
ORDER BY SUM(searches) DESC, keyword
LIMIT 12"""),
    # ---------------------------------------------------------------- growth
    "sign_ups": _card("growth", "growth_users_daily", """
SELECT signup_date, SUM(sign_ups) AS sign_ups
FROM {mart}
WHERE {in_market} AND signup_date BETWEEN %(start)s AND %(end)s
GROUP BY signup_date
ORDER BY signup_date"""),
    # Only accounts that have had their 7 (or 30) days count towards the share that bought in them.
    "sign_up_sources": _card("growth", "growth_users_daily", """
SELECT signup_source, signup_platform, SUM(sign_ups) AS sign_ups,
SUM(CASE WHEN signup_date <= CAST(%(end)s AS DATE) - INTERVAL 7 DAY THEN sign_ups ELSE 0 END) AS had_7_days,
SUM(CASE WHEN signup_date <= CAST(%(end)s AS DATE) - INTERVAL 7 DAY THEN ordered_within_7d ELSE 0 END) AS ordered_in_7_days,
SUM(CASE WHEN signup_date <= CAST(%(end)s AS DATE) - INTERVAL 30 DAY THEN sign_ups ELSE 0 END) AS had_30_days,
SUM(CASE WHEN signup_date <= CAST(%(end)s AS DATE) - INTERVAL 30 DAY THEN ordered_within_30d ELSE 0 END) AS ordered_in_30_days
FROM {mart}
WHERE {in_market} AND signup_date BETWEEN %(start)s AND %(end)s
GROUP BY signup_source, signup_platform"""),
    "new_and_returning": _card("growth", "growth_new_vs_returning_daily", """
SELECT order_date, SUM(new_buyer_gmv_usd) AS new_sales, SUM(returning_buyer_gmv_usd) AS returning_sales,
SUM(new_buyer_orders) AS new_orders, SUM(returning_buyer_orders) AS returning_orders
FROM {mart}
WHERE {in_market} AND order_date BETWEEN %(start)s AND %(end)s
GROUP BY order_date
ORDER BY order_date"""),
    "segments": _card("growth", "growth_buyer_segments", """
SELECT segment, COUNT(*) AS buyers, SUM(monetary_usd) AS sales, SUM(frequency) AS orders, AVG(recency_days) AS recency_days
FROM {mart}
WHERE {in_market}
GROUP BY segment"""),
    "buyer_cohorts": _card("growth", "growth_buyer_cohort_retention", """
SELECT cohort_month, months_since_first_order AS months_since, SUM(buyers) AS active
FROM {mart}
WHERE {in_market} AND cohort_month >= %(first_full_month)s
GROUP BY cohort_month, months_since_first_order
ORDER BY cohort_month, months_since_first_order"""),
    "lifetime_value": _card("growth", "growth_buyer_lifetime_value", """
SELECT cohort_month, SUM(buyers) AS buyers, MIN(days_since_cohort_closed) AS days_since_closed,
SUM(average_spend_usd_30d * buyers) AS spend_30_weighted, SUM(average_spend_usd_90d * buyers) AS spend_90_weighted,
SUM(average_spend_usd_180d * buyers) AS spend_180_weighted
FROM {mart}
WHERE {in_market} AND cohort_month >= %(first_full_month)s
GROUP BY cohort_month
ORDER BY cohort_month DESC
LIMIT 12"""),
    "carts": _card("growth", "growth_cart_abandonment", """
SELECT platform, SUM(carts) AS carts, SUM(checked_out) AS checked_out, SUM(abandoned) AS abandoned,
SUM(still_active) AS still_active, SUM(abandoned_value_usd) AS abandoned_value
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY platform
ORDER BY SUM(carts) DESC"""),
    # --------------------------------------------------------------- sellers
    "shop_standing": _card("sellers", "seller_shop_health", """
SELECT standing, COUNT(*) AS shops, SUM(gmv_usd_90d) AS sales,
SUM(CASE WHEN meets_preferred_criteria THEN 1 ELSE 0 END) AS meet_preferred_criteria
FROM {mart}
WHERE {in_market} AND shop_status <> 'closed'
GROUP BY standing"""),
    "shops_to_watch": _card("sellers", "seller_shop_health", """
SELECT shop_id, shop_name, market_code, shop_type, standing, penalty_points_quarter AS penalty_points,
gmv_usd_90d AS sales, late_shipment_rate, non_fulfilment_rate, chat_response_rate, rating_average
FROM {mart}
WHERE {in_market} AND shop_status <> 'closed' AND standing IN ('restricted', 'warned')
ORDER BY gmv_usd_90d DESC, shop_id
LIMIT 12"""),
    "onboarding": _card("sellers", "seller_onboarding_funnel", """
SELECT SUM(shops_opened) AS opened, SUM(shops_verified) AS verified, SUM(shops_with_listing) AS with_listing,
SUM(shops_with_sale) AS with_sale, SUM(average_days_to_verify * shops_verified) AS days_to_verify_weighted,
SUM(average_days_to_first_listing * shops_with_listing) AS days_to_listing_weighted,
SUM(average_days_to_first_sale * shops_with_sale) AS days_to_sale_weighted
FROM {mart}
WHERE {in_market} AND {in_months}"""),
    # A share of one market's sales; the shares of several markets cannot be added.
    "concentration": _card("sellers", "seller_concentration", """
SELECT market_code, SUM(shops) AS shops, SUM(CASE WHEN `percentile` <= 1 THEN share_of_gmv ELSE 0 END) AS top_1,
SUM(CASE WHEN `percentile` <= 10 THEN share_of_gmv ELSE 0 END) AS top_10,
SUM(CASE WHEN `percentile` <= 50 THEN share_of_gmv ELSE 0 END) AS top_50
FROM {mart}
GROUP BY market_code
ORDER BY top_10 DESC"""),
    "shop_types": _card("sellers", "seller_shop_type_performance", """
SELECT shop_type, SUM(gmv_usd) AS sales, SUM(orders) AS orders, SUM(fee_revenue_usd) AS fees, SUM(ad_revenue_usd) AS ads
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY shop_type
ORDER BY sales DESC"""),
    "shipping_service": _card("sellers", "seller_fulfilment_sla", """
SELECT shop_type, SUM(shipped_orders) AS shipped, SUM(late_shipments) AS late,
SUM(average_hours_to_ship * shipped_orders) AS hours_to_ship_weighted, SUM(delivered_parcels) AS delivered,
SUM(on_time_delivery_rate * delivered_parcels) AS on_time
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY shop_type
ORDER BY shipped DESC"""),
    "chat_service": _card("sellers", "seller_chat_response_performance", """
SELECT shop_type, SUM(chats) AS chats, SUM(chats_answered) AS answered, SUM(chats_answered_in_time) AS answered_in_time,
SUM(average_first_response_minutes * chats_answered) AS minutes_weighted
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY shop_type
ORDER BY SUM(chats) DESC"""),
    "shop_cohorts": _card("sellers", "seller_cohorts", """
WITH shops_joined AS (
SELECT cohort_month, SUM(shops) AS shops
FROM (
SELECT market_code, cohort_month, MAX(cohort_shops) AS shops
FROM {mart}
WHERE {in_market} AND cohort_month >= %(first_full_month)s
GROUP BY market_code, cohort_month
) AS by_market
GROUP BY cohort_month
)
SELECT c.cohort_month, c.months_since_joining AS months_since, MAX(j.shops) AS joined, SUM(c.selling_shops) AS active
FROM {mart} AS c
INNER JOIN shops_joined AS j ON j.cohort_month = c.cohort_month
WHERE {in_market}
GROUP BY c.cohort_month, c.months_since_joining
ORDER BY c.cohort_month, c.months_since_joining"""),
    "moderation": _card("sellers", "seller_listing_moderation", """
SELECT month_start, SUM(listings_reviewed) AS reviewed, SUM(listings_approved) AS approved, SUM(listings_banned) AS banned,
SUM(banned_as_counterfeit) AS counterfeit, SUM(banned_as_prohibited) AS prohibited, SUM(shops_suspended) AS suspended,
SUM(shops_penalised) AS penalised, SUM(penalty_points) AS penalty_points
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY month_start
ORDER BY month_start DESC"""),
    # ------------------------------------------------------------- marketing
    # The same event runs in several markets: one row for it.
    "campaigns": _card("marketing", "marketing_campaign_performance", """
SELECT campaign_name, campaign_type, start_date, end_date, COUNT(*) AS markets, SUM(campaign_gmv_usd) AS sales,
SUM(campaign_orders) AS orders, SUM(campaign_shops) AS shops, SUM(seller_discount_usd) AS discount,
SUM(market_gmv_usd) AS market_sales
FROM {mart}
WHERE {in_market} AND start_date BETWEEN %(start)s AND %(end)s
GROUP BY campaign_name, campaign_type, start_date, end_date
ORDER BY sales DESC, start_date DESC
LIMIT 12"""),
    "vouchers": _card("marketing", "marketing_voucher_performance", """
SELECT funded_by, voucher_type, SUM(uses) AS uses, SUM(discount_usd) AS discount, SUM(order_value_usd) AS order_value
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY funded_by, voucher_type
ORDER BY discount DESC"""),
    "affiliate_channels": _card("marketing", "marketing_affiliate_performance", """
SELECT main_channel, SUM(conversions) AS conversions, SUM(sales_usd) AS sales, SUM(commission_usd) AS commission,
SUM(rejection_rate * conversions) AS rejected
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY main_channel
ORDER BY sales DESC"""),
    "affiliate_leaders": _card("marketing", "marketing_affiliate_leaderboard", """
SELECT affiliate_id, market_code, tier, main_channel, follower_count, orders, sales_usd AS sales,
commission_usd AS commission, rejection_rate
FROM {mart}
WHERE {in_market}
ORDER BY sales_usd DESC, affiliate_id
LIMIT 10"""),
    "live": _card("marketing", "marketing_live_performance", """
SELECT month_start, SUM(sessions) AS sessions, SUM(viewers) AS viewers, SUM(orders) AS orders, SUM(sales_usd) AS sales
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY month_start
ORDER BY month_start DESC"""),
    "coins": _card("marketing", "marketing_coin_economy_monthly", """
SELECT month_start, SUM(earned_on_orders + earned_on_reviews + earned_on_check_ins) AS earned, SUM(given_back) AS given_back,
SUM(spent) AS spent, SUM(expired) AS expired, SUM(outstanding_value_usd) AS outstanding_value
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY month_start
ORDER BY month_start DESC"""),
    # ----------------------------------------------------------- advertising
    "ads_by_type": _card("advertising", "ads_performance_daily", """
SELECT campaign_type, SUM(impressions) AS impressions, SUM(clicks) AS clicks, SUM(orders) AS orders,
SUM(spend_usd) AS spend, SUM(sales_usd) AS sales
FROM {mart}
WHERE {in_market} AND stat_date BETWEEN %(start)s AND %(end)s
GROUP BY campaign_type
ORDER BY spend DESC"""),
    "ads_trend": _card("advertising", "ads_performance_daily", """
SELECT stat_date, SUM(spend_usd) AS spend, SUM(sales_usd) AS sales, SUM(advertisers) AS advertisers
FROM {mart}
WHERE {in_market} AND stat_date BETWEEN %(start)s AND %(end)s
GROUP BY stat_date
ORDER BY stat_date"""),
    "advertisers": _card("advertising", "ads_advertiser_summary", """
SELECT shop_id, shop_name, market_code, shop_type, spend_usd AS spend, ad_sales_usd AS ad_sales, gmv_usd AS sales, clicks
FROM {mart}
WHERE {in_market}
ORDER BY spend_usd DESC, shop_id
LIMIT 12"""),
    "keywords": _card("advertising", "ads_keyword_performance", """
SELECT keyword, SUM(spend_usd) AS spend, SUM(clicks) AS clicks, SUM(searches) AS searches,
SUM(CASE WHEN searches IS NOT NULL THEN clicks END) AS clicks_with_searches
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY keyword
ORDER BY spend DESC, keyword
LIMIT 12"""),
    # ------------------------------------------------------------- logistics
    "carriers": _card("logistics", "logistics_performance", """
SELECT carrier_name, SUM(parcels) AS parcels, SUM(delivered) AS delivered, SUM(failed) AS failed,
SUM(on_time_delivery_rate * delivered) AS on_time, SUM(average_days_in_transit * delivered) AS days_weighted,
SUM(shipping_cost_usd) AS cost, SUM(cod_parcels) AS cod_parcels, SUM(cod_refusal_rate * cod_parcels) AS cod_refused
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY carrier_name
ORDER BY SUM(parcels) DESC
LIMIT 15"""),
    "returns": _card("logistics", "logistics_returns_by_reason", """
SELECT return_reason, SUM(requests) AS requests, SUM(refunded) AS refunded, SUM(refund_usd) AS refund,
SUM(average_hours_to_resolve * requests) AS hours_weighted,
SUM(CASE WHEN average_hours_to_resolve IS NOT NULL THEN requests END) AS hours_volume
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY return_reason
ORDER BY SUM(requests) DESC"""),
    "disputes": _card("logistics", "logistics_dispute_analysis", """
SELECT return_reason, SUM(requests) AS requests, SUM(disputed) AS disputed, SUM(disputed_refunded) AS to_buyer,
SUM(disputed_rejected) AS to_seller, SUM(disputed_open) AS still_open,
SUM(average_hours_to_resolve_disputed * (disputed_refunded + disputed_rejected)) AS hours_weighted
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY return_reason
ORDER BY SUM(disputed) DESC"""),
    "stock": _card("logistics", "logistics_inventory_health", """
SELECT level1_category_name AS category, SUM(variants) AS variants, SUM(low_stock) AS low_stock,
SUM(out_of_stock) AS out_of_stock, SUM(stock_value_usd) AS stock_value
FROM {mart}
WHERE {in_market}
GROUP BY level1_category_name
ORDER BY SUM(low_stock + out_of_stock) / SUM(variants) DESC"""),
    "fulfilment_centres": _card("logistics", "logistics_fulfilment_centre_activity", """
SELECT fulfilment_centre_code AS code, fulfilment_centre_name AS name, city, market_code, is_active, shops, variants,
units_held, out_of_stock_variants, parcels_30d
FROM {mart}
WHERE {in_market}
ORDER BY parcels_30d DESC, code"""),
    # --------------------------------------------------------------- finance
    "revenue": _card("finance", "finance_revenue_daily", """
SELECT SUM(CASE WHEN date_day >= %(start)s THEN revenue_usd ELSE 0 END) AS revenue,
SUM(CASE WHEN date_day < %(start)s THEN revenue_usd ELSE 0 END) AS before_revenue,
SUM(CASE WHEN date_day >= %(start)s THEN commission_usd ELSE 0 END) AS commission,
SUM(CASE WHEN date_day < %(start)s THEN commission_usd ELSE 0 END) AS before_commission,
SUM(CASE WHEN date_day >= %(start)s THEN service_fee_usd ELSE 0 END) AS service_fee,
SUM(CASE WHEN date_day < %(start)s THEN service_fee_usd ELSE 0 END) AS before_service_fee,
SUM(CASE WHEN date_day >= %(start)s THEN transaction_fee_usd ELSE 0 END) AS transaction_fee,
SUM(CASE WHEN date_day < %(start)s THEN transaction_fee_usd ELSE 0 END) AS before_transaction_fee,
SUM(CASE WHEN date_day >= %(start)s THEN ad_revenue_usd ELSE 0 END) AS ads,
SUM(CASE WHEN date_day < %(start)s THEN ad_revenue_usd ELSE 0 END) AS before_ads,
SUM(CASE WHEN date_day >= %(start)s THEN settled_gmv_usd ELSE 0 END) AS settled_sales,
SUM(CASE WHEN date_day >= %(start)s THEN paid_to_sellers_usd ELSE 0 END) AS paid_to_sellers
FROM {mart}
WHERE {in_market} AND date_day BETWEEN %(before_start)s AND %(end)s"""),
    "revenue_months": _card("finance", "finance_revenue_daily", """
SELECT CAST(DATE_TRUNC('month', date_day) AS DATE) AS month_start, SUM(commission_usd) AS commission,
SUM(service_fee_usd) AS service_fee, SUM(transaction_fee_usd) AS transaction_fee, SUM(ad_revenue_usd) AS ads,
SUM(settled_gmv_usd) AS settled_sales
FROM {mart}
WHERE {in_market} AND date_day >= %(first_full_month)s
GROUP BY CAST(DATE_TRUNC('month', date_day) AS DATE)
ORDER BY month_start"""),
    # Each market in its own currency, so one row each.
    "settlement_control": _card("finance", "finance_settlement_reconciliation", """
SELECT market_code, SUM(completed_orders) AS completed_orders, SUM(orders_without_settlement) AS without_settlement,
SUM(settlements_that_do_not_add_up) AS do_not_add_up, SUM(settlements_without_wallet_income) AS without_wallet_income,
SUM(settled_amount) AS settled_amount, SUM(difference) AS difference
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY market_code
ORDER BY SUM(completed_orders) DESC"""),
    "payouts": _card("finance", "finance_seller_payouts_monthly", """
SELECT month_start, SUM(shops_paid) AS shops_paid, SUM(order_income_usd) AS income, SUM(withdrawals_usd) AS withdrawals,
SUM(ad_top_ups_usd) AS ad_top_ups, SUM(penalties_usd) AS penalties, SUM(adjustments_usd) AS adjustments
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY month_start
ORDER BY month_start DESC"""),
    "shipping_subsidy": _card("finance", "finance_shipping_subsidy", """
SELECT service_level, SUM(settled_orders) AS orders, SUM(paid_by_buyers_usd) AS paid_by_buyers,
SUM(platform_rebate_usd) AS paid_by_platform, SUM(carrier_cost_usd) AS carrier_cost, SUM(difference_usd) AS difference
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY service_level
ORDER BY carrier_cost DESC"""),
    "payment_methods": _card("finance", "finance_payment_method_mix", """
SELECT payment_method_type, SUM(checkouts) AS checkouts, SUM(checkout_value_usd) AS value,
SUM(paid_rate * checkouts) AS paid
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY payment_method_type
ORDER BY SUM(checkouts) DESC"""),
    # `attempts` is repeated on every reason of a method and month, so it is taken once.
    "payment_failures": _card("finance", "finance_payment_failure_analysis", """
SELECT payment_method_type, SUM(attempts) AS attempts, SUM(failed) AS failed, SUM(failed_amount) AS failed_amount,
SUM(insufficient_funds) AS insufficient_funds, SUM(bank_declined) AS bank_declined, SUM(timed_out) AS timed_out,
SUM(authentication_failed) AS authentication_failed
FROM (
SELECT market_code, month_start, payment_method_id, payment_method_type, MAX(attempts) AS attempts,
SUM(failed_attempts) AS failed, SUM(failed_amount_usd) AS failed_amount,
SUM(CASE WHEN failure_reason = 'insufficient_funds' THEN failed_attempts ELSE 0 END) AS insufficient_funds,
SUM(CASE WHEN failure_reason = 'bank_declined' THEN failed_attempts ELSE 0 END) AS bank_declined,
SUM(CASE WHEN failure_reason = 'timeout' THEN failed_attempts ELSE 0 END) AS timed_out,
SUM(CASE WHEN failure_reason = 'authentication_failed' THEN failed_attempts ELSE 0 END) AS authentication_failed
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY market_code, month_start, payment_method_id, payment_method_type
) AS by_method
GROUP BY payment_method_type
ORDER BY SUM(failed) DESC"""),
    "cash_on_delivery": _card("finance", "finance_cod_performance", """
SELECT payment_kind, SUM(orders) AS orders, SUM(gmv_usd) AS value, SUM(cancelled_orders) AS cancelled,
SUM(parcels) AS parcels, SUM(failed_deliveries) AS failed_deliveries
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY payment_kind
ORDER BY payment_kind"""),
    # --------------------------------------------------------------- support
    "tickets_trend": _card("support", "support_overview_weekly", """
SELECT week_start, SUM(CASE WHEN requester_type = 'buyer' THEN tickets ELSE 0 END) AS buyers,
SUM(CASE WHEN requester_type = 'seller' THEN tickets ELSE 0 END) AS sellers
FROM {mart}
WHERE {in_market} AND week_start BETWEEN %(start)s AND %(end)s
GROUP BY week_start
ORDER BY week_start"""),
    "ticket_categories": _card("support", "support_overview_weekly", """
SELECT ticket_category, SUM(tickets) AS tickets, SUM(resolved_tickets) AS resolved,
SUM(average_hours_to_first_response * tickets) AS response_weighted,
SUM(CASE WHEN average_hours_to_first_response IS NOT NULL THEN tickets END) AS response_volume,
SUM(average_hours_to_resolution * resolved_tickets) AS resolution_weighted,
SUM(average_satisfaction * tickets) AS satisfaction_weighted,
SUM(CASE WHEN average_satisfaction IS NOT NULL THEN tickets END) AS satisfaction_volume
FROM {mart}
WHERE {in_market} AND week_start BETWEEN %(start)s AND %(end)s
GROUP BY ticket_category
ORDER BY SUM(tickets) DESC"""),
    "ratings": _card("support", "support_ratings_summary", """
SELECT level1_category_name AS category, SUM(reviews) AS reviews, SUM(average_rating * reviews) AS rating_weighted,
SUM(low_rating_share * reviews) AS low_ratings, SUM(seller_reply_rate * reviews) AS replied
FROM {mart}
WHERE {in_market} AND {in_months}
GROUP BY level1_category_name
ORDER BY SUM(average_rating * reviews) / SUM(reviews)"""),
}

TABS = tuple(dict.fromkeys(card.tab for card in CARDS.values()))

# The markets, and the days the data covers in each. The page's "today" is the newest of them.
STATUS_MART = "commercial_kpi_daily"
_STATUS = """
SELECT market_code, MIN(date_day) AS data_start_date, MAX(date_day) AS as_of_date
FROM {mart}
GROUP BY market_code
ORDER BY market_code"""


class Statements:
    """The cards' SQL, bound to where the marts are."""

    def __init__(self, tables: str):
        self._tables = tables
        self._cards = {key: card.sql.replace("{mart}", self._at(card.mart)) for key, card in CARDS.items()}
        self.status = _STATUS.replace("{mart}", self._at(STATUS_MART)).strip()
        self._built = {tab: self._built_sql(tab) for tab in TABS}

    def _at(self, mart: str) -> str:
        return table(self._tables, mart)

    def _built_sql(self, tab: str) -> str:
        # _time is when a row's file was written. Every build writes the whole mart again.
        marts = dict.fromkeys(card.mart for card in CARDS.values() if card.tab == tab)
        return " UNION ALL ".join(
            f"SELECT '{mart}' AS mart, MAX(_time) AS built_at FROM {self._at(mart)}"
            for mart in marts)

    def card(self, key: str) -> str:
        return self._cards[key]

    def built(self, tab: str) -> str:
        return self._built[tab]
