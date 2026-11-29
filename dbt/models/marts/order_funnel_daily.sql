-- Per market and day: how far the orders placed that day have got, and how long each step took.
SELECT
    market_code,
    order_date,
    COUNT(*) AS orders_placed,
    COUNT_IF(is_confirmed) AS orders_confirmed,
    COUNT_IF(shipped_at IS NOT NULL) AS orders_shipped,
    COUNT_IF(delivered_at IS NOT NULL) AS orders_delivered,
    COUNT_IF(is_completed) AS orders_completed,
    COUNT_IF(is_cancelled) AS orders_cancelled,
    ROUND(COUNT_IF(is_confirmed) / NULLIF(COUNT(*), 0), 4) AS confirmation_rate,
    ROUND(COUNT_IF(is_completed) / NULLIF(COUNT_IF(is_confirmed), 0), 4) AS completion_rate,
    ROUND(AVG(CASE WHEN NOT is_cod THEN (UNIX_TIMESTAMP(paid_at) - UNIX_TIMESTAMP(ordered_at)) / 3600 END), 1) AS average_hours_to_pay,
    ROUND(AVG(hours_to_ship), 1) AS average_hours_to_ship,
    ROUND(AVG(hours_to_deliver), 1) AS average_hours_to_deliver,
    ROUND(AVG((UNIX_TIMESTAMP(completed_at) - UNIX_TIMESTAMP(delivered_at)) / 3600), 1) AS average_hours_to_complete
FROM {{ ref('fct_orders') }}
GROUP BY market_code, order_date
ORDER BY market_code, order_date
