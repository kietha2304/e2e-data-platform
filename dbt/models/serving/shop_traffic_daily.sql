-- A shop's traffic and conversion per day. Visitors are added up over the
-- shop's products, so a buyer who looked at two products counts twice.
WITH traffic AS (
    SELECT
        shop_id,
        traffic_date,
        SUM(impressions) AS impressions,
        SUM(page_views) AS page_views,
        SUM(unique_visitors) AS unique_visitors,
        SUM(add_to_carts) AS add_to_carts
    FROM {{ ref('fct_product_traffic_daily') }}
    GROUP BY shop_id, traffic_date
),

sales AS (
    SELECT
        shop_id,
        order_date,
        COUNT_IF(NOT is_cancelled) AS orders,
        COUNT(DISTINCT CASE WHEN NOT is_cancelled THEN user_id END) AS buyers
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed
    GROUP BY shop_id, order_date
)

SELECT
    COALESCE(t.shop_id, s.shop_id) AS shop_id,
    COALESCE(t.traffic_date, s.order_date) AS traffic_date,
    CAST(COALESCE(t.impressions, 0) AS BIGINT) AS impressions,
    CAST(COALESCE(t.page_views, 0) AS BIGINT) AS page_views,
    CAST(COALESCE(t.unique_visitors, 0) AS BIGINT) AS unique_visitors,
    CAST(COALESCE(t.add_to_carts, 0) AS BIGINT) AS add_to_carts,
    CAST(COALESCE(s.orders, 0) AS INT) AS orders,
    CAST(COALESCE(s.buyers, 0) AS INT) AS buyers,
    CAST(COALESCE(s.orders, 0) / NULLIF(t.unique_visitors, 0) AS DECIMAL(8, 4)) AS conversion_rate
FROM traffic AS t
FULL OUTER JOIN sales AS s ON s.shop_id = t.shop_id AND s.order_date = t.traffic_date
ORDER BY shop_id, traffic_date
