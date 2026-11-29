{{ config(tags=['daily']) }}

-- Failed payment attempts per market, payment method, month and reason, as a share of all attempts with the method.
WITH payments AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('month', payment_date) AS DATE) AS month_start,
        payment_method_id,
        payment_method_type,
        payment_status,
        failure_reason,
        amount_usd
    FROM {{ ref('fct_payments') }}
),

attempts AS (
    SELECT market_code, month_start, payment_method_id, COUNT(*) AS attempts
    FROM payments
    GROUP BY market_code, month_start, payment_method_id
)

SELECT
    p.market_code,
    p.month_start,
    p.payment_method_id,
    pm.payment_method_name,
    p.payment_method_type,
    COALESCE(p.failure_reason, 'unknown') AS failure_reason,
    COUNT(*) AS failed_attempts,
    MAX(a.attempts) AS attempts,
    ROUND(COUNT(*) / NULLIF(MAX(a.attempts), 0), 4) AS share_of_attempts,
    ROUND(SUM(p.amount_usd), 2) AS failed_amount_usd
FROM payments AS p
INNER JOIN attempts AS a
    ON a.market_code = p.market_code AND a.month_start = p.month_start AND a.payment_method_id = p.payment_method_id
LEFT JOIN {{ ref('dim_payment_methods') }} AS pm ON pm.payment_method_id = p.payment_method_id
WHERE p.payment_status = 'failed'
GROUP BY p.market_code, p.month_start, p.payment_method_id, pm.payment_method_name, p.payment_method_type, COALESCE(p.failure_reason, 'unknown')
ORDER BY p.market_code, p.month_start, p.payment_method_id, failure_reason
