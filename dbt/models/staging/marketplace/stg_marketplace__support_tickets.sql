SELECT
    ticket_id,
    requester_type,
    user_id,
    shop_id,
    order_id,
    category,
    priority,
    channel,
    status AS ticket_status,
    satisfaction_score,
    created_at,
    first_response_at,
    resolved_at,
    updated_at
FROM {{ source('silver_marketplace', 'support_tickets') }}
WHERE NOT _is_deleted
