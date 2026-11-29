{{ config(tags=['daily']) }}

-- From being shown to being bought, per market, top-level category and day.
WITH level1 AS (
    SELECT DISTINCT level1_category_id, level1_category_name FROM {{ ref('dim_categories') }}
),

traffic AS (
    SELECT
        market_code,
        activity_date,
        level1_category_id,
        SUM(impressions) AS impressions,
        SUM(page_views) AS page_views,
        SUM(unique_visitors) AS unique_visitors,
        SUM(add_to_carts) AS add_to_carts,
        SUM(units_sold) AS units_sold
    FROM {{ ref('fct_product_daily') }}
    GROUP BY market_code, activity_date, level1_category_id
),

orders AS (
    SELECT market_code, order_date, level1_category_id, COUNT(DISTINCT order_id) AS orders
    FROM {{ ref('fct_order_items') }}
    WHERE is_confirmed AND NOT is_cancelled
    GROUP BY market_code, order_date, level1_category_id
)

SELECT
    t.market_code,
    t.activity_date,
    t.level1_category_id,
    c.level1_category_name,
    t.impressions,
    t.page_views,
    t.unique_visitors,
    t.add_to_carts,
    COALESCE(o.orders, 0) AS orders,
    t.units_sold,
    ROUND(t.page_views / NULLIF(t.impressions, 0), 4) AS view_rate,
    ROUND(t.add_to_carts / NULLIF(t.page_views, 0), 4) AS add_to_cart_rate,
    ROUND(COALESCE(o.orders, 0) / NULLIF(t.add_to_carts, 0), 4) AS cart_to_order_rate,
    ROUND(COALESCE(o.orders, 0) / NULLIF(t.unique_visitors, 0), 4) AS conversion_rate
FROM traffic AS t
LEFT JOIN orders AS o
    ON o.market_code = t.market_code AND o.order_date = t.activity_date AND o.level1_category_id <=> t.level1_category_id
LEFT JOIN level1 AS c ON c.level1_category_id = t.level1_category_id
ORDER BY t.market_code, t.activity_date, t.level1_category_id
