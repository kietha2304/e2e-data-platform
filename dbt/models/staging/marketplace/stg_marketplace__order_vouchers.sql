SELECT
    order_voucher_id,
    order_id,
    voucher_id,
    discount_amount,
    funded_by,
    created_at
FROM {{ source('silver_marketplace', 'order_vouchers') }}
WHERE NOT _is_deleted
