SELECT
    return_id,
    order_id,
    user_id,
    return_type,
    reason,
    status AS return_status,
    is_disputed,
    refund_amount,
    requested_at,
    resolved_at,
    updated_at
FROM {{ source('silver_marketplace', 'returns') }}
WHERE NOT _is_deleted
