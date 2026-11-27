SELECT
    refund_id,
    payment_id,
    order_id,
    return_id,
    amount,
    reason AS refund_reason,
    status AS refund_status,
    refunded_at,
    created_at AS requested_at
FROM {{ source('silver_shop', 'refunds') }}
WHERE NOT _is_deleted
