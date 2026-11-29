SELECT
    voucher_id,
    market_code,
    issuer_type,
    shop_id,
    code,
    voucher_type,
    discount_value,
    max_discount_amount,
    min_spend,
    total_quantity,
    claimed_count,
    used_count,
    starts_at,
    ends_at,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'vouchers') }}
WHERE NOT _is_deleted
