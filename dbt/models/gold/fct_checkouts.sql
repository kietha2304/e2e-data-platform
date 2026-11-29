{{ config(partition_by=['months(checkout_date)']) }}

-- One row per checkout: what a buyer paid for in one go.
WITH payments AS (
    SELECT
        checkout_id,
        COUNT(*) AS payment_attempts,
        COUNT_IF(payment_status = 'failed') AS failed_payment_attempts,
        COUNT_IF(payment_status = 'succeeded') > 0 AS is_paid,
        MIN(CASE WHEN payment_status = 'succeeded' THEN created_at END) AS first_paid_at
    FROM {{ ref('stg_marketplace__payments') }}
    GROUP BY checkout_id
)

SELECT
    c.checkout_id,
    c.user_id,
    c.cart_id,
    c.market_code,
    c.currency_code,
    c.platform,
    c.payment_method_id,
    pm.method_type AS payment_method_type,
    c.order_count,
    c.total_amount,
    ROUND(c.total_amount * x.usd_rate, 2) AS total_amount_usd,
    CAST(FROM_UTC_TIMESTAMP(c.created_at, m.timezone) AS DATE) AS checkout_date,
    c.created_at AS checked_out_at,
    COALESCE(p.payment_attempts, 0) AS payment_attempts,
    COALESCE(p.failed_payment_attempts, 0) AS failed_payment_attempts,
    COALESCE(p.is_paid, FALSE) AS is_paid,
    p.first_paid_at
FROM {{ ref('stg_marketplace__checkouts') }} AS c
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = c.market_code
LEFT JOIN {{ ref('stg_marketplace__payment_methods') }} AS pm ON pm.payment_method_id = c.payment_method_id
LEFT JOIN payments AS p ON p.checkout_id = c.checkout_id
LEFT JOIN {{ ref('dim_exchange_rates') }} AS x
    ON x.currency_code = c.currency_code
    AND x.date_day = CAST(FROM_UTC_TIMESTAMP(c.created_at, m.timezone) AS DATE)
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(c.created_at, m.timezone) AS DATE)) AS DATE), c.market_code, c.user_id, CAST(FROM_UTC_TIMESTAMP(c.created_at, m.timezone) AS DATE)
