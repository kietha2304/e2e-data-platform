{{ config(tags=['daily']) }}

-- What vouchers cost and what was bought with them, by who paid for them.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', order_date) AS DATE) AS month_start,
    funded_by,
    voucher_type,
    COUNT(*) AS uses,
    COUNT(DISTINCT user_id) AS buyers,
    COUNT(DISTINCT voucher_id) AS vouchers_used,
    ROUND(SUM(discount_amount_usd), 2) AS discount_usd,
    ROUND(SUM(order_items_amount_usd), 2) AS order_value_usd,
    ROUND(SUM(discount_amount_usd) / NULLIF(SUM(order_items_amount_usd), 0), 4) AS discount_rate
FROM {{ ref('fct_voucher_uses') }}
WHERE is_confirmed AND NOT is_cancelled
GROUP BY market_code, CAST(DATE_TRUNC('month', order_date) AS DATE), funded_by, voucher_type
ORDER BY 1, 2, 3, 4
