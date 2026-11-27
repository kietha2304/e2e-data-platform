SELECT
    ticket_id,
    customer_id,
    order_id,
    category AS ticket_category,
    priority,
    channel AS contact_channel,
    status AS ticket_status,
    opened_at,
    first_response_at,
    resolved_at,
    satisfaction_score
FROM {{ source('silver_shop', 'support_tickets') }}
WHERE NOT _is_deleted
