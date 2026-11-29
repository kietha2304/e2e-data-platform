SELECT
    payment_id,
    checkout_id,
    order_id,
    payment_method_id,
    currency_code,
    amount,
    status AS payment_status,
    failure_reason,
    provider_reference,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'payments') }}
WHERE NOT _is_deleted
