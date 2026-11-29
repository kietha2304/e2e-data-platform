{{ config(partition_by=['months(payment_date)']) }}

-- One row per payment attempt.
SELECT
    p.payment_id,
    p.checkout_id,
    p.order_id,
    c.user_id,
    c.market_code,
    p.currency_code,
    p.payment_method_id,
    pm.method_type AS payment_method_type,
    p.payment_status,
    p.payment_status = 'succeeded' AS is_successful,
    p.failure_reason,
    p.amount,
    ROUND(p.amount * x.usd_rate, 2) AS amount_usd,
    CAST(FROM_UTC_TIMESTAMP(p.created_at, m.timezone) AS DATE) AS payment_date,
    p.created_at AS attempted_at
FROM {{ ref('stg_marketplace__payments') }} AS p
INNER JOIN {{ ref('stg_marketplace__checkouts') }} AS c ON c.checkout_id = p.checkout_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = c.market_code
LEFT JOIN {{ ref('stg_marketplace__payment_methods') }} AS pm ON pm.payment_method_id = p.payment_method_id
LEFT JOIN {{ ref('dim_exchange_rates') }} AS x
    ON x.currency_code = p.currency_code
    AND x.date_day = CAST(FROM_UTC_TIMESTAMP(p.created_at, m.timezone) AS DATE)
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(p.created_at, m.timezone) AS DATE)) AS DATE), c.market_code, c.user_id, CAST(FROM_UTC_TIMESTAMP(p.created_at, m.timezone) AS DATE)
