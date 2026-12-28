{{ config(tags=['daily']) }}

-- How buyers pay per market and month, and how often paying fails.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', checkout_date) AS DATE) AS month_start,
    payment_method_type,
    COUNT(*) AS checkouts,
    ROUND(SUM(total_amount_usd), 2) AS checkout_value_usd,
    ROUND(COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY market_code, CAST(DATE_TRUNC('month', checkout_date) AS DATE)), 4) AS share_of_checkouts,
    ROUND(COUNT_IF(is_paid) / COUNT(*), 4) AS paid_rate,
    ROUND(SUM(failed_payment_attempts) / NULLIF(SUM(payment_attempts), 0), 4) AS failed_attempt_rate
FROM {{ ref('fct_checkouts') }}
GROUP BY market_code, CAST(DATE_TRUNC('month', checkout_date) AS DATE), payment_method_type
ORDER BY 1, 2, 3
