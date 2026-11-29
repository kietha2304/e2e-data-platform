{{ config(tags=['daily']) }}

-- Cash on delivery against prepaid orders, per market and month.
WITH orders AS (
    SELECT
        o.market_code,
        CAST(DATE_TRUNC('month', o.order_date) AS DATE) AS month_start,
        CASE WHEN o.is_cod THEN 'cod' ELSE 'prepaid' END AS payment_kind,
        o.is_cancelled,
        o.is_completed,
        o.items_amount_usd,
        s.shipment_id,
        s.is_delivery_failed
    FROM {{ ref('fct_orders') }} AS o
    LEFT JOIN {{ ref('fct_shipments') }} AS s ON s.order_id = o.order_id
    WHERE o.is_confirmed
)

SELECT
    market_code,
    month_start,
    payment_kind,
    COUNT(*) AS orders,
    ROUND(COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (PARTITION BY market_code, month_start), 0), 4) AS share_of_orders,
    ROUND(SUM(items_amount_usd), 2) AS gmv_usd,
    ROUND(SUM(items_amount_usd) / NULLIF(COUNT(*), 0), 2) AS average_order_value_usd,
    COUNT_IF(is_cancelled) AS cancelled_orders,
    ROUND(COUNT_IF(is_cancelled) / NULLIF(COUNT(*), 0), 4) AS cancellation_rate,
    COUNT(shipment_id) AS parcels,
    COUNT_IF(is_delivery_failed) AS failed_deliveries,
    ROUND(COUNT_IF(is_delivery_failed) / NULLIF(COUNT(shipment_id), 0), 4) AS failed_delivery_rate,
    COUNT_IF(is_completed) AS completed_orders,
    ROUND(COUNT_IF(is_completed) / NULLIF(COUNT(*), 0), 4) AS completion_rate
FROM orders
GROUP BY market_code, month_start, payment_kind
ORDER BY market_code, month_start, payment_kind
