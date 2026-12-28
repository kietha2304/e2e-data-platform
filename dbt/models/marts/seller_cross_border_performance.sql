{{ config(tags=['daily']) }}

-- Local against cross-border shops per market and month of the order: sales, delivery, returns and ratings.
WITH returned AS (
    SELECT order_id, COUNT(*) AS requests
    FROM {{ ref('fct_returns') }}
    GROUP BY order_id
),

rated AS (
    SELECT i.order_id, SUM(r.rating) AS stars, COUNT(*) AS ratings
    FROM {{ ref('fct_product_reviews') }} AS r
    INNER JOIN {{ ref('fct_order_items') }} AS i ON i.order_item_id = r.order_item_id
    WHERE r.is_published
    GROUP BY i.order_id
)

SELECT
    o.market_code,
    CAST(DATE_TRUNC('month', o.order_date) AS DATE) AS month_start,
    s.is_cross_border,
    COUNT(DISTINCT o.shop_id) AS selling_shops,
    COUNT(*) AS orders,
    ROUND(SUM(o.items_amount_usd), 2) AS gmv_usd,
    ROUND(SUM(o.items_amount_usd) / NULLIF(COUNT(*), 0), 2) AS average_order_value_usd,
    ROUND(AVG(sh.days_in_transit), 2) AS average_days_in_transit,
    ROUND(COUNT_IF(sh.is_on_time) / NULLIF(COUNT_IF(sh.is_delivered), 0), 4) AS on_time_delivery_rate,
    COUNT(rt.order_id) AS orders_with_return,
    ROUND(COUNT(rt.order_id) / NULLIF(COUNT(*), 0), 4) AS return_request_rate,
    COALESCE(SUM(rd.ratings), 0) AS ratings,
    ROUND(SUM(rd.stars) / NULLIF(SUM(rd.ratings), 0), 2) AS average_rating
FROM {{ ref('fct_orders') }} AS o
LEFT JOIN {{ ref('dim_shops') }} AS s ON s.shop_id = o.shop_id
LEFT JOIN {{ ref('fct_shipments') }} AS sh ON sh.order_id = o.order_id
LEFT JOIN returned AS rt ON rt.order_id = o.order_id
LEFT JOIN rated AS rd ON rd.order_id = o.order_id
WHERE o.is_confirmed AND NOT o.is_cancelled
GROUP BY o.market_code, CAST(DATE_TRUNC('month', o.order_date) AS DATE), s.is_cross_border
ORDER BY o.market_code, month_start, s.is_cross_border
