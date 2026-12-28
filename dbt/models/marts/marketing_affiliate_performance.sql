{{ config(tags=['daily']) }}

-- Sales through affiliates and what they cost in commission.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', order_date) AS DATE) AS month_start,
    affiliate_tier,
    main_channel,
    COUNT(DISTINCT affiliate_id) AS affiliates,
    COUNT(*) AS conversions,
    COUNT(DISTINCT order_id) AS orders,
    ROUND(SUM(line_amount_usd), 2) AS sales_usd,
    ROUND(SUM(CASE WHEN conversion_status IN ('approved', 'paid') THEN commission_amount_usd ELSE 0 END), 2) AS commission_usd,
    ROUND(COUNT_IF(conversion_status = 'rejected') / COUNT(*), 4) AS rejection_rate
FROM {{ ref('fct_affiliate_conversions') }}
GROUP BY market_code, CAST(DATE_TRUNC('month', order_date) AS DATE), affiliate_tier, main_channel
ORDER BY 1, 2, 3, 4
