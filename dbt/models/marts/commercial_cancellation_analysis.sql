{{ config(tags=['daily']) }}

-- Cancelled orders per market and month: who cancelled, why, and what was lost.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', order_date) AS DATE) AS month_start,
    cancelled_by,
    cancel_reason,
    is_cod,
    COUNT(*) AS cancelled_orders,
    ROUND(SUM(items_amount_usd), 2) AS lost_gmv_usd,
    ROUND(COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (PARTITION BY market_code, CAST(DATE_TRUNC('month', order_date) AS DATE)), 0), 4) AS share_of_cancellations,
    ROUND(AVG((UNIX_TIMESTAMP(cancelled_at) - UNIX_TIMESTAMP(ordered_at)) / 3600), 1) AS average_hours_to_cancel
FROM {{ ref('fct_orders') }}
WHERE is_cancelled
GROUP BY market_code, CAST(DATE_TRUNC('month', order_date) AS DATE), cancelled_by, cancel_reason, is_cod
ORDER BY market_code, month_start, cancelled_by, cancel_reason, is_cod
