{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(activity_date)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_orders', 'event': 'order_date'},
     {'silver': 'product_daily_traffic', 'event': 'traffic_date'},
     {'silver': 'ad_daily_stats', 'event': 'stat_date'},
     {'silver': 'chat_conversations', 'event': 'started_at'},
     {'silver': 'returns', 'event': 'requested_at'},
     {'silver': 'exchange_rates', 'event': 'rate_date'}],
    reference=['markets']
) %}

-- One row per shop and day with any activity: what the shop sold, its traffic,
-- its advertising, its chats and its returns. The counterpart of the serving
-- tables for the marts. Each measure is counted on its own day.
WITH sales AS (
    SELECT
        shop_id,
        order_date AS activity_date,
        MAX(market_code) AS market_code,
        COUNT_IF(NOT is_cancelled) AS orders,
        COUNT(DISTINCT CASE WHEN NOT is_cancelled THEN user_id END) AS buyers,
        SUM(CASE WHEN NOT is_cancelled THEN total_quantity ELSE 0 END) AS units_sold,
        SUM(CASE WHEN NOT is_cancelled THEN items_amount ELSE 0 END) AS sales_amount,
        SUM(CASE WHEN NOT is_cancelled THEN items_amount_usd ELSE 0 END) AS sales_amount_usd,
        COUNT_IF(is_cancelled) AS cancelled_orders
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed
    {{ months_from(first_month, 'order_date', prefix='AND') }}
    GROUP BY shop_id, order_date
),

traffic AS (
    SELECT
        shop_id,
        traffic_date AS activity_date,
        MAX(market_code) AS market_code,
        SUM(impressions) AS impressions,
        SUM(page_views) AS page_views,
        SUM(unique_visitors) AS unique_visitors,
        SUM(add_to_carts) AS add_to_carts
    FROM {{ ref('fct_product_traffic_daily') }}
    {{ months_from(first_month, 'traffic_date') }}
    GROUP BY shop_id, traffic_date
),

ads AS (
    SELECT
        shop_id,
        stat_date AS activity_date,
        MAX(market_code) AS market_code,
        SUM(impressions) AS ad_impressions,
        SUM(clicks) AS ad_clicks,
        SUM(spend) AS ad_spend,
        SUM(spend_usd) AS ad_spend_usd,
        SUM(orders) AS ad_orders,
        SUM(sales_amount) AS ad_sales_amount,
        SUM(sales_amount_usd) AS ad_sales_amount_usd
    FROM {{ ref('fct_ad_daily') }}
    {{ months_from(first_month, 'stat_date') }}
    GROUP BY shop_id, stat_date
),

chats AS (
    SELECT
        shop_id,
        chat_date AS activity_date,
        MAX(market_code) AS market_code,
        COUNT(*) AS chats,
        COUNT_IF(is_answered_in_time) AS chats_answered_in_time
    FROM {{ ref('fct_chats') }}
    {{ months_from(first_month, 'chat_date') }}
    GROUP BY shop_id, chat_date
),

return_requests AS (
    SELECT
        shop_id,
        request_date AS activity_date,
        MAX(market_code) AS market_code,
        COUNT(*) AS returns_requested
    FROM {{ ref('fct_returns') }}
    {{ months_from(first_month, 'request_date') }}
    GROUP BY shop_id, request_date
),

days AS (
    SELECT shop_id, activity_date, MAX(market_code) AS market_code
    FROM (
        SELECT shop_id, activity_date, market_code FROM sales
        UNION ALL
        SELECT shop_id, activity_date, market_code FROM traffic
        UNION ALL
        SELECT shop_id, activity_date, market_code FROM ads
        UNION ALL
        SELECT shop_id, activity_date, market_code FROM chats
        UNION ALL
        SELECT shop_id, activity_date, market_code FROM return_requests
    )
    GROUP BY shop_id, activity_date
)

SELECT
    d.shop_id,
    d.activity_date,
    d.market_code,
    m.currency_code,
    COALESCE(s.orders, 0) AS orders,
    COALESCE(s.buyers, 0) AS buyers,
    COALESCE(s.units_sold, 0) AS units_sold,
    COALESCE(s.sales_amount, 0) AS sales_amount,
    ROUND(COALESCE(s.sales_amount_usd, 0), 2) AS sales_amount_usd,
    COALESCE(s.cancelled_orders, 0) AS cancelled_orders,
    COALESCE(t.impressions, 0) AS impressions,
    COALESCE(t.page_views, 0) AS page_views,
    COALESCE(t.unique_visitors, 0) AS unique_visitors,
    COALESCE(t.add_to_carts, 0) AS add_to_carts,
    COALESCE(a.ad_impressions, 0) AS ad_impressions,
    COALESCE(a.ad_clicks, 0) AS ad_clicks,
    COALESCE(a.ad_spend, 0) AS ad_spend,
    ROUND(COALESCE(a.ad_spend_usd, 0), 2) AS ad_spend_usd,
    COALESCE(a.ad_orders, 0) AS ad_orders,
    COALESCE(a.ad_sales_amount, 0) AS ad_sales_amount,
    ROUND(COALESCE(a.ad_sales_amount_usd, 0), 2) AS ad_sales_amount_usd,
    COALESCE(c.chats, 0) AS chats,
    COALESCE(c.chats_answered_in_time, 0) AS chats_answered_in_time,
    COALESCE(r.returns_requested, 0) AS returns_requested,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM days AS d
LEFT JOIN {{ ref('dim_markets') }} AS m ON m.market_code = d.market_code
LEFT JOIN sales AS s ON s.shop_id = d.shop_id AND s.activity_date = d.activity_date
LEFT JOIN traffic AS t ON t.shop_id = d.shop_id AND t.activity_date = d.activity_date
LEFT JOIN ads AS a ON a.shop_id = d.shop_id AND a.activity_date = d.activity_date
LEFT JOIN chats AS c ON c.shop_id = d.shop_id AND c.activity_date = d.activity_date
LEFT JOIN return_requests AS r ON r.shop_id = d.shop_id AND r.activity_date = d.activity_date
ORDER BY TRUNC(d.activity_date, 'MM'), d.market_code, d.shop_id, d.activity_date
