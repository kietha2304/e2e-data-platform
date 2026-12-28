{{ config(tags=['daily']) }}

-- How fast shops ship and parcels arrive, per market, kind of shop and month of the order.
WITH pre_orders AS (
    SELECT i.order_id, BOOL_OR(p.is_pre_order) AS has_pre_order
    FROM {{ ref('fct_order_items') }} AS i
    INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = i.product_id
    GROUP BY i.order_id
)

SELECT
    o.market_code,
    CAST(DATE_TRUNC('month', o.order_date) AS DATE) AS month_start,
    s.shop_type,
    COUNT(*) AS orders,
    COUNT_IF(o.shipped_at IS NOT NULL) AS shipped_orders,
    ROUND(AVG(o.hours_to_ship), 1) AS average_hours_to_ship,
    COUNT_IF(o.is_late_shipment) AS late_shipments,
    ROUND(COUNT_IF(o.is_late_shipment) / NULLIF(COUNT_IF(o.shipped_at IS NOT NULL), 0), 4) AS late_shipment_rate,
    COUNT_IF(COALESCE(po.has_pre_order, FALSE)) AS pre_order_orders,
    ROUND(COUNT_IF(COALESCE(po.has_pre_order, FALSE)) / NULLIF(COUNT(*), 0), 4) AS pre_order_share,
    COUNT_IF(sh.is_delivered) AS delivered_parcels,
    ROUND(COUNT_IF(sh.is_on_time) / NULLIF(COUNT_IF(sh.is_delivered), 0), 4) AS on_time_delivery_rate,
    ROUND(AVG(sh.days_in_transit), 2) AS average_days_in_transit
FROM {{ ref('fct_orders') }} AS o
LEFT JOIN {{ ref('dim_shops') }} AS s ON s.shop_id = o.shop_id
LEFT JOIN {{ ref('fct_shipments') }} AS sh ON sh.order_id = o.order_id
LEFT JOIN pre_orders AS po ON po.order_id = o.order_id
WHERE o.is_confirmed AND NOT o.is_cancelled
GROUP BY o.market_code, CAST(DATE_TRUNC('month', o.order_date) AS DATE), s.shop_type
ORDER BY o.market_code, month_start, s.shop_type
