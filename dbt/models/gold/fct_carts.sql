-- One row per shopping cart. Carts stay here after the application has purged
-- them, so conversion can be followed for longer than 30 days.
{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='cart_id',
    partition_by=['months(cart_date)']
) }}

WITH
{% if is_incremental() %}
changed AS (
    SELECT cart_id FROM {{ source('silver_shop', 'carts') }} WHERE {{ changed_since_last_run() }}
    UNION
    SELECT cart_id FROM {{ source('silver_shop', 'cart_items') }} WHERE {{ changed_since_last_run() }}
),
{% endif %}

carts AS (
    SELECT * FROM {{ ref('stg_shop__carts') }}
    {{ only_changed('cart_id') }}
),

-- What was in the cart at the end. A line the customer removed does not count;
-- a line that went when the cart was purged does.
items AS (
    SELECT
        ci.cart_id,
        COUNT(*) AS item_count,
        SUM(ci.quantity) AS total_quantity,
        SUM(ci.line_amount) AS cart_amount
    FROM {{ ref('stg_shop__cart_items') }} AS ci
    INNER JOIN carts AS c ON c.cart_id = ci.cart_id
    WHERE NOT ci.is_deleted
       OR (c.is_purged AND ci.deleted_at >= c.purged_at - INTERVAL 1 MINUTE)
    GROUP BY ci.cart_id
)

SELECT
    c.cart_id,
    c.customer_id,
    c.channel,
    c.cart_status,
    c.order_id,
    c.cart_status = 'converted' AS is_converted,
    c.cart_status = 'abandoned' AS is_abandoned,
    CAST(c.created_at AS DATE) AS cart_date,
    c.created_at,
    COALESCE(i.item_count, 0) AS item_count,
    COALESCE(i.total_quantity, 0) AS total_quantity,
    COALESCE(i.cart_amount, 0) AS cart_amount,
    CASE WHEN c.cart_status = 'converted'
         THEN ROUND((UNIX_TIMESTAMP(c.updated_at) - UNIX_TIMESTAMP(c.created_at)) / 60, 1) END AS minutes_to_convert,
    c.is_purged,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM carts AS c
LEFT JOIN items AS i ON i.cart_id = c.cart_id
