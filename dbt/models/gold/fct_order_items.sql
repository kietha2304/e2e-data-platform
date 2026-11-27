{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='order_item_id',
    partition_by=['months(order_date)'],
    post_hook="{{ delete_rows_deleted_at_source('order_items', 'order_item_id') }}"
) }}

WITH
{% if is_incremental() %}
-- Lines to recompute: those that changed, those of an order that changed, and
-- those in a return that changed. Written as unions of plain joins: an OR
-- around an IN (subquery) makes Spark fall back to a cross join here.
changed_orders AS (
    SELECT order_id FROM {{ source('silver_shop', 'orders') }} WHERE {{ changed_since_last_run() }}
),

changed_returns AS (
    SELECT return_id FROM {{ source('silver_shop', 'returns') }} WHERE {{ changed_since_last_run() }}
),

changed AS (
    SELECT order_item_id FROM {{ source('silver_shop', 'order_items') }} WHERE {{ changed_since_last_run() }}
    UNION
    SELECT i.order_item_id
    FROM {{ source('silver_shop', 'order_items') }} AS i
    INNER JOIN changed_orders AS o ON o.order_id = i.order_id
    UNION
    SELECT order_item_id FROM {{ source('silver_shop', 'return_items') }} WHERE {{ changed_since_last_run() }}
    UNION
    SELECT ri.order_item_id
    FROM {{ source('silver_shop', 'return_items') }} AS ri
    INNER JOIN changed_returns AS r ON r.return_id = ri.return_id
),
{% endif %}

items AS (
    SELECT * FROM {{ ref('stg_shop__order_items') }}
    {{ only_changed('order_item_id') }}
),

-- Units sent back in returns the shop accepted. Returns are few, so this reads
-- all of them on every run.
returned AS (
    SELECT
        ri.order_item_id,
        SUM(ri.quantity) AS returned_quantity
    FROM {{ ref('stg_shop__return_items') }} AS ri
    INNER JOIN {{ ref('stg_shop__returns') }} AS r ON r.return_id = ri.return_id
    WHERE r.return_status IN ('approved', 'received', 'refunded')
    GROUP BY ri.order_item_id
)

SELECT
    i.order_item_id,
    i.order_id,
    o.customer_id,
    i.product_id,
    o.order_date,
    o.order_status,
    o.is_completed,
    o.channel,
    i.quantity,
    i.unit_price,
    i.gross_amount,
    i.discount_amount,
    i.net_amount,
    p.unit_cost,
    i.quantity * p.unit_cost AS cost_amount,
    i.net_amount - i.quantity * p.unit_cost AS margin_amount,
    COALESCE(r.returned_quantity, 0) AS returned_quantity,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM items AS i
INNER JOIN {{ ref('stg_shop__orders') }} AS o ON o.order_id = i.order_id
LEFT JOIN {{ ref('stg_shop__products') }} AS p ON p.product_id = i.product_id
LEFT JOIN returned AS r ON r.order_item_id = i.order_item_id
