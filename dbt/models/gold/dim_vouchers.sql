SELECT
    v.voucher_id,
    v.market_code,
    v.issuer_type,
    v.shop_id,
    v.code AS voucher_code,
    v.voucher_type,
    v.discount_value,
    v.max_discount_amount,
    v.min_spend,
    v.total_quantity,
    v.claimed_count,
    v.used_count,
    ROUND(v.used_count / NULLIF(v.claimed_count, 0), 4) AS use_rate,
    v.starts_at,
    v.ends_at,
    v.ends_at < CURRENT_TIMESTAMP() AS is_expired
FROM {{ ref('stg_marketplace__vouchers') }} AS v
ORDER BY v.market_code, v.voucher_id
