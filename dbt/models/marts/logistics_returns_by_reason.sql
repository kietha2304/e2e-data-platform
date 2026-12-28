{{ config(tags=['daily']) }}

-- Return and refund requests per market, reason and month.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', request_date) AS DATE) AS month_start,
    return_reason,
    return_type,
    COUNT(*) AS requests,
    COUNT_IF(is_refunded) AS refunded,
    COUNT_IF(is_disputed) AS disputed,
    ROUND(COUNT_IF(is_disputed) / COUNT(*), 4) AS dispute_rate,
    SUM(units) AS units,
    ROUND(SUM(refund_amount_usd), 2) AS refund_usd,
    ROUND(AVG(hours_to_resolve), 1) AS average_hours_to_resolve
FROM {{ ref('fct_returns') }}
GROUP BY market_code, CAST(DATE_TRUNC('month', request_date) AS DATE), return_reason, return_type
ORDER BY 1, 2, 3, 4
