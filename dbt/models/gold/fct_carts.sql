{{ config(partition_by=['months(cart_date)']) }}

-- One row per shopping cart.
WITH items AS (
    SELECT
        cart_id,
        COUNT(*) AS items,
        SUM(quantity) AS units,
        SUM(quantity * unit_price) AS cart_value
    FROM {{ ref('stg_marketplace__cart_items') }}
    GROUP BY cart_id
)

SELECT
    c.cart_id,
    c.user_id,
    u.market_code,
    m.currency_code,
    c.platform,
    c.cart_status,
    c.cart_status = 'checked_out' AS is_checked_out,
    c.cart_status = 'abandoned' AS is_abandoned,
    COALESCE(i.items, 0) AS items,
    COALESCE(i.units, 0) AS units,
    COALESCE(i.cart_value, 0) AS cart_value,
    CAST(FROM_UTC_TIMESTAMP(c.created_at, COALESCE(m.timezone, 'UTC')) AS DATE) AS cart_date,
    c.created_at,
    c.updated_at
FROM {{ ref('stg_marketplace__carts') }} AS c
LEFT JOIN {{ ref('stg_marketplace__users') }} AS u ON u.user_id = c.user_id
LEFT JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = u.market_code
LEFT JOIN items AS i ON i.cart_id = c.cart_id
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(c.created_at, COALESCE(m.timezone, 'UTC')) AS DATE)) AS DATE), u.market_code, c.user_id, CAST(FROM_UTC_TIMESTAMP(c.created_at, COALESCE(m.timezone, 'UTC')) AS DATE)
