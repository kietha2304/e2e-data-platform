{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(activity_date)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_order_items', 'event': 'order_date'},
     {'silver': 'product_daily_traffic', 'event': 'traffic_date'},
     {'silver': 'ad_daily_stats', 'event': 'stat_date'},
     {'silver': 'exchange_rates', 'event': 'rate_date'}],
    copies=[{'from': 'dim_products', 'key': 'product_id', 'columns': ['level1_category_id'], 'event': 'activity_date'}],
    reference=['markets']
) %}

-- One row per product and day on which it was sold, viewed or advertised.
WITH sales AS (
    SELECT
        product_id,
        order_date AS activity_date,
        MAX(shop_id) AS shop_id,
        MAX(market_code) AS market_code,
        COUNT(DISTINCT order_id) AS orders,
        SUM(quantity) AS units_sold,
        SUM(line_amount) AS sales_amount,
        SUM(line_amount_usd) AS sales_amount_usd
    FROM {{ ref('fct_order_items') }}
    WHERE is_confirmed AND NOT is_cancelled
    {{ months_from(first_month, 'order_date', prefix='AND') }}
    GROUP BY product_id, order_date
),

traffic AS (
    SELECT product_id, traffic_date AS activity_date, shop_id, market_code, impressions, page_views, unique_visitors, add_to_carts
    FROM {{ ref('fct_product_traffic_daily') }}
    {{ months_from(first_month, 'traffic_date') }}
),

ads AS (
    SELECT
        product_id,
        stat_date AS activity_date,
        MAX(shop_id) AS shop_id,
        MAX(market_code) AS market_code,
        SUM(impressions) AS ad_impressions,
        SUM(clicks) AS ad_clicks,
        SUM(spend) AS ad_spend,
        SUM(spend_usd) AS ad_spend_usd
    FROM {{ ref('fct_ad_daily') }}
    {{ months_from(first_month, 'stat_date') }}
    GROUP BY product_id, stat_date
),

days AS (
    SELECT product_id, activity_date, MAX(shop_id) AS shop_id, MAX(market_code) AS market_code
    FROM (
        SELECT product_id, activity_date, shop_id, market_code FROM sales
        UNION ALL
        SELECT product_id, activity_date, shop_id, market_code FROM traffic
        UNION ALL
        SELECT product_id, activity_date, shop_id, market_code FROM ads
    )
    GROUP BY product_id, activity_date
)

SELECT
    d.product_id,
    d.activity_date,
    d.shop_id,
    d.market_code,
    m.currency_code,
    p.level1_category_id,
    COALESCE(s.orders, 0) AS orders,
    COALESCE(s.units_sold, 0) AS units_sold,
    COALESCE(s.sales_amount, 0) AS sales_amount,
    ROUND(COALESCE(s.sales_amount_usd, 0), 2) AS sales_amount_usd,
    COALESCE(t.impressions, 0) AS impressions,
    COALESCE(t.page_views, 0) AS page_views,
    COALESCE(t.unique_visitors, 0) AS unique_visitors,
    COALESCE(t.add_to_carts, 0) AS add_to_carts,
    COALESCE(a.ad_impressions, 0) AS ad_impressions,
    COALESCE(a.ad_clicks, 0) AS ad_clicks,
    COALESCE(a.ad_spend, 0) AS ad_spend,
    ROUND(COALESCE(a.ad_spend_usd, 0), 2) AS ad_spend_usd,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM days AS d
LEFT JOIN {{ ref('dim_markets') }} AS m ON m.market_code = d.market_code
LEFT JOIN {{ ref('dim_products') }} AS p ON p.product_id = d.product_id
LEFT JOIN sales AS s ON s.product_id = d.product_id AND s.activity_date = d.activity_date
LEFT JOIN traffic AS t ON t.product_id = d.product_id AND t.activity_date = d.activity_date
LEFT JOIN ads AS a ON a.product_id = d.product_id AND a.activity_date = d.activity_date
ORDER BY TRUNC(d.activity_date, 'MM'), d.market_code, d.shop_id, d.activity_date
