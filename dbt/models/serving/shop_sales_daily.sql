-- A shop's sales per day. Read by the merchant insights app; sorted by shop so
-- that one shop's rows sit together in the files.
WITH orders AS (
    SELECT
        *,
        MIN(CASE WHEN NOT is_cancelled THEN order_date END) OVER (PARTITION BY shop_id, user_id) AS first_order_date_at_shop
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed
)

SELECT
    shop_id,
    order_date,
    CAST(COUNT_IF(NOT is_cancelled) AS INT) AS orders,
    CAST(COUNT(DISTINCT CASE WHEN NOT is_cancelled THEN user_id END) AS INT) AS buyers,
    CAST(COUNT(DISTINCT CASE WHEN NOT is_cancelled AND order_date = first_order_date_at_shop THEN user_id END) AS INT) AS new_buyers,
    CAST(SUM(CASE WHEN NOT is_cancelled THEN total_quantity ELSE 0 END) AS INT) AS units_sold,
    CAST(SUM(CASE WHEN NOT is_cancelled THEN items_amount ELSE 0 END) AS DECIMAL(16, 2)) AS sales_amount,
    CAST(COUNT_IF(is_cancelled) AS INT) AS cancelled_orders,
    CAST(SUM(CASE WHEN is_cancelled THEN items_amount ELSE 0 END) AS DECIMAL(16, 2)) AS cancelled_amount,
    CAST(COUNT_IF(is_completed) AS INT) AS completed_orders,
    CAST(SUM(CASE WHEN NOT is_cancelled THEN shop_voucher_amount ELSE 0 END) AS DECIMAL(16, 2)) AS shop_voucher_amount,
    CAST(SUM(CASE WHEN NOT is_cancelled THEN refunded_amount ELSE 0 END) AS DECIMAL(16, 2)) AS refund_amount,
    CAST(SUM(CASE WHEN NOT is_cancelled THEN items_amount ELSE 0 END) / NULLIF(COUNT_IF(NOT is_cancelled), 0) AS DECIMAL(16, 2)) AS average_order_value
FROM orders
GROUP BY shop_id, order_date
ORDER BY shop_id, order_date
