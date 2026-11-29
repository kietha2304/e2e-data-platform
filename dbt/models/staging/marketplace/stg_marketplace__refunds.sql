SELECT
    refund_id,
    order_id,
    payment_id,
    return_id,
    amount,
    reason,
    status AS refund_status,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'refunds') }}
WHERE NOT _is_deleted
