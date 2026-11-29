{{ config(partition_by=['months(claim_date)']) }}

-- One row per voucher saved to a user's wallet.
SELECT
    c.voucher_claim_id,
    c.voucher_id,
    c.user_id,
    v.market_code,
    v.issuer_type,
    v.shop_id,
    v.voucher_type,
    c.claim_status,
    c.claim_status = 'used' AS is_used,
    c.claim_status = 'expired' AS is_expired,
    CAST(FROM_UTC_TIMESTAMP(c.claimed_at, m.timezone) AS DATE) AS claim_date,
    c.claimed_at,
    c.used_at,
    ROUND((UNIX_TIMESTAMP(c.used_at) - UNIX_TIMESTAMP(c.claimed_at)) / 86400, 1) AS days_to_use
FROM {{ ref('stg_marketplace__voucher_claims') }} AS c
INNER JOIN {{ ref('stg_marketplace__vouchers') }} AS v ON v.voucher_id = c.voucher_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = v.market_code
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(c.claimed_at, m.timezone) AS DATE)) AS DATE), v.market_code, c.user_id, CAST(FROM_UTC_TIMESTAMP(c.claimed_at, m.timezone) AS DATE)
