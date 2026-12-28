{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(order_date)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_orders', 'event': 'order_date'}]
) %}

-- A shop's sales per day. Read by the merchant insights app; sorted by shop so
-- that one shop's rows sit together in the files.
--
-- A buyer is new on the day of their first order at the shop that was not cancelled. That
-- day is looked up in all orders. When it moves, because an order is cancelled later, the
-- days before that order stay as they were, so replacing the months from there on is enough.
WITH first_orders AS (
    SELECT shop_id, user_id, MIN(order_date) AS first_order_date
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed AND NOT is_cancelled
    GROUP BY shop_id, user_id
),

orders AS (
    SELECT o.*, f.first_order_date AS first_order_date_at_shop
    FROM {{ ref('fct_orders') }} AS o
    LEFT JOIN first_orders AS f ON f.shop_id = o.shop_id AND f.user_id = o.user_id
    WHERE o.is_confirmed
    {{ months_from(first_month, 'o.order_date', prefix='AND') }}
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
    CAST(SUM(CASE WHEN NOT is_cancelled THEN items_amount ELSE 0 END) / NULLIF(COUNT_IF(NOT is_cancelled), 0) AS DECIMAL(16, 2)) AS average_order_value,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM orders
GROUP BY shop_id, order_date
ORDER BY TRUNC(order_date, 'MM'), shop_id, order_date
