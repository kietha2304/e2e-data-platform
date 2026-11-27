{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='order_id',
    partition_by=['months(order_date)'],
    post_hook="{{ delete_rows_deleted_at_source('orders', 'order_id') }}"
) }}

WITH
{% if is_incremental() %}
-- Orders to recompute: those that changed, and those with a line, payment,
-- refund, parcel or status change that did.
changed AS (
    SELECT order_id FROM {{ source('silver_shop', 'orders') }} WHERE {{ changed_since_last_run() }}
    UNION
    SELECT order_id FROM {{ source('silver_shop', 'order_items') }} WHERE {{ changed_since_last_run() }}
    UNION
    SELECT order_id FROM {{ source('silver_shop', 'payments') }} WHERE {{ changed_since_last_run() }}
    UNION
    SELECT order_id FROM {{ source('silver_shop', 'refunds') }} WHERE {{ changed_since_last_run() }}
    UNION
    SELECT order_id FROM {{ source('silver_shop', 'order_status_history') }} WHERE {{ changed_since_last_run() }}
),
{% endif %}

orders AS (
    SELECT * FROM {{ ref('stg_shop__orders') }}
    {{ only_changed('order_id') }}
),

items AS (
    SELECT
        order_id,
        COUNT(*) AS item_count,
        SUM(quantity) AS total_quantity
    FROM {{ ref('stg_shop__order_items') }}
    {{ only_changed('order_id') }}
    GROUP BY order_id
),

payments AS (
    SELECT
        order_id,
        SUM(CASE WHEN payment_status <> 'failed' THEN amount ELSE 0 END) AS paid_amount,
        COUNT_IF(payment_status = 'failed') AS failed_payment_attempts,
        MAX_BY(payment_method, CASE WHEN payment_status <> 'failed' THEN attempted_at END) AS payment_method
    FROM {{ ref('stg_shop__payments') }}
    {{ only_changed('order_id') }}
    GROUP BY order_id
),

refunds AS (
    SELECT
        order_id,
        SUM(amount) AS refunded_amount
    FROM {{ ref('stg_shop__refunds') }}
    WHERE refund_status = 'completed'
    {{ only_changed('order_id', prefix='AND') }}
    GROUP BY order_id
),

-- When the order first reached each status.
milestones AS (
    SELECT
        order_id,
        MIN(CASE WHEN order_status = 'paid' THEN changed_at END) AS paid_at,
        MIN(CASE WHEN order_status = 'shipped' THEN changed_at END) AS shipped_at,
        MIN(CASE WHEN order_status = 'delivered' THEN changed_at END) AS delivered_at,
        MIN(CASE WHEN order_status = 'cancelled' THEN changed_at END) AS cancelled_at
    FROM {{ ref('stg_shop__order_status_history') }}
    {{ only_changed('order_id') }}
    GROUP BY order_id
),

first_orders AS (
    SELECT customer_id, MIN(order_id) AS first_order_id
    FROM {{ ref('stg_shop__orders') }}
    GROUP BY customer_id
)

SELECT
    o.order_id,
    o.customer_id,
    o.promotion_id,
    a.country_code AS ship_to_country_code,
    o.channel,
    o.order_date,
    o.ordered_at,
    o.order_status,
    o.is_completed,
    o.order_status = 'cancelled' AS is_cancelled,
    o.order_id = f.first_order_id AS is_first_order,
    o.currency,
    COALESCE(i.item_count, 0) AS item_count,
    COALESCE(i.total_quantity, 0) AS total_quantity,
    o.subtotal_amount,
    o.discount_amount,
    o.subtotal_amount - o.discount_amount AS net_revenue,
    o.shipping_amount,
    o.tax_amount,
    o.total_amount,
    COALESCE(p.paid_amount, 0) AS paid_amount,
    COALESCE(r.refunded_amount, 0) AS refunded_amount,
    COALESCE(p.failed_payment_attempts, 0) AS failed_payment_attempts,
    p.payment_method,
    m.paid_at,
    m.shipped_at,
    m.delivered_at,
    m.cancelled_at,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM orders AS o
LEFT JOIN items AS i ON i.order_id = o.order_id
LEFT JOIN payments AS p ON p.order_id = o.order_id
LEFT JOIN refunds AS r ON r.order_id = o.order_id
LEFT JOIN milestones AS m ON m.order_id = o.order_id
LEFT JOIN first_orders AS f ON f.customer_id = o.customer_id
LEFT JOIN {{ ref('stg_shop__customer_addresses') }} AS a ON a.address_id = o.shipping_address_id
