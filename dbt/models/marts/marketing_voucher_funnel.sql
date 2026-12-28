{{ config(tags=['daily']) }}

-- Vouchers from issue to use, per market, month they start, issuer and type, and what their discounts cost.
WITH cost AS (
    SELECT voucher_id, COUNT(*) AS uses, SUM(discount_amount_usd) AS discount_usd
    FROM {{ ref('fct_voucher_uses') }}
    WHERE is_confirmed AND NOT is_cancelled
    GROUP BY voucher_id
)

SELECT
    v.market_code,
    CAST(DATE_TRUNC('month', FROM_UTC_TIMESTAMP(v.starts_at, m.timezone)) AS DATE) AS month_start,
    v.issuer_type,
    v.voucher_type,
    COUNT(*) AS vouchers,
    SUM(v.total_quantity) AS quantity_issued,
    SUM(v.claimed_count) AS claimed,
    SUM(v.used_count) AS used,
    ROUND(SUM(v.claimed_count) / NULLIF(SUM(v.total_quantity), 0), 4) AS claim_rate,
    ROUND(SUM(v.used_count) / NULLIF(SUM(v.claimed_count), 0), 4) AS use_rate,
    COALESCE(SUM(c.uses), 0) AS uses_on_sales,
    ROUND(COALESCE(SUM(c.discount_usd), 0), 2) AS discount_usd
FROM {{ ref('dim_vouchers') }} AS v
INNER JOIN {{ ref('dim_markets') }} AS m ON m.market_code = v.market_code
LEFT JOIN cost AS c ON c.voucher_id = v.voucher_id
GROUP BY v.market_code, CAST(DATE_TRUNC('month', FROM_UTC_TIMESTAMP(v.starts_at, m.timezone)) AS DATE), v.issuer_type, v.voucher_type
ORDER BY v.market_code, month_start, v.issuer_type, v.voucher_type
