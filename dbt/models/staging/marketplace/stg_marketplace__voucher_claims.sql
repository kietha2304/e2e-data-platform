SELECT
    voucher_claim_id,
    voucher_id,
    user_id,
    status AS claim_status,
    claimed_at,
    used_at,
    updated_at
FROM {{ source('silver_marketplace', 'voucher_claims') }}
WHERE NOT _is_deleted
