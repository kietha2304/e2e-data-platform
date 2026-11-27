SELECT
    return_id,
    order_id,
    status AS return_status,
    reason AS return_reason,
    requested_at,
    received_at
FROM {{ source('silver_shop', 'returns') }}
WHERE NOT _is_deleted
