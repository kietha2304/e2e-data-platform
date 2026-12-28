{{ config(tags=['daily']) }}

-- Live-stream selling per market and month.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', session_date) AS DATE) AS month_start,
    COUNT(*) AS sessions,
    COUNT(DISTINCT shop_id) AS shops,
    SUM(total_viewers) AS viewers,
    ROUND(AVG(duration_minutes), 0) AS average_duration_minutes,
    SUM(orders) AS orders,
    SUM(units_sold) AS units_sold,
    ROUND(SUM(sales_amount_usd), 2) AS sales_usd,
    ROUND(SUM(orders) / NULLIF(SUM(total_viewers), 0), 4) AS orders_per_viewer
FROM {{ ref('fct_live_sessions') }}
GROUP BY market_code, CAST(DATE_TRUNC('month', session_date) AS DATE)
ORDER BY 1, 2
