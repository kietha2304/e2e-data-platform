{{ config(tags=['daily']) }}

-- Return requests sellers contested, per market, reason and month: how many, how they ended and how long they took.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', request_date) AS DATE) AS month_start,
    return_reason,
    COUNT(*) AS requests,
    COUNT_IF(is_disputed) AS disputed,
    ROUND(COUNT_IF(is_disputed) / NULLIF(COUNT(*), 0), 4) AS dispute_rate,
    COUNT_IF(is_disputed AND return_status = 'refunded') AS disputed_refunded,
    COUNT_IF(is_disputed AND return_status = 'rejected') AS disputed_rejected,
    COUNT_IF(is_disputed AND return_status NOT IN ('refunded', 'rejected', 'cancelled')) AS disputed_open,
    ROUND(
        COUNT_IF(is_disputed AND return_status = 'refunded') / NULLIF(COUNT_IF(is_disputed AND return_status IN ('refunded', 'rejected')), 0),
        4
    ) AS buyer_win_rate,
    ROUND(SUM(CASE WHEN is_disputed THEN refund_amount_usd ELSE 0 END), 2) AS disputed_refund_usd,
    ROUND(AVG(CASE WHEN is_disputed THEN hours_to_resolve END), 1) AS average_hours_to_resolve_disputed,
    ROUND(AVG(CASE WHEN NOT is_disputed THEN hours_to_resolve END), 1) AS average_hours_to_resolve_undisputed
FROM {{ ref('fct_returns') }}
GROUP BY market_code, CAST(DATE_TRUNC('month', request_date) AS DATE), return_reason
ORDER BY market_code, month_start, return_reason
