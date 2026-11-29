SELECT
    withdrawal_id,
    shop_id,
    amount,
    bank_name,
    status AS withdrawal_status,
    requested_at,
    completed_at,
    updated_at
FROM {{ source('silver_marketplace', 'shop_withdrawals') }}
WHERE NOT _is_deleted
