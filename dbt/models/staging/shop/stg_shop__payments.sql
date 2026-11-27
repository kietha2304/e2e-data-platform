SELECT
    payment_id,
    order_id,
    method AS payment_method,
    amount,
    status AS payment_status,
    paid_at,
    created_at AS attempted_at
FROM {{ source('silver_shop', 'payments') }}
WHERE NOT _is_deleted
