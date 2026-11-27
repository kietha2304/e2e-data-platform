SELECT
    ticket_id,
    customer_id,
    order_id,
    ticket_category,
    priority,
    contact_channel,
    ticket_status,
    ticket_status IN ('resolved', 'closed') AS is_resolved,
    opened_at,
    CAST(opened_at AS DATE) AS open_date,
    first_response_at,
    resolved_at,
    ROUND((UNIX_TIMESTAMP(first_response_at) - UNIX_TIMESTAMP(opened_at)) / 3600, 2) AS hours_to_first_response,
    ROUND((UNIX_TIMESTAMP(resolved_at) - UNIX_TIMESTAMP(opened_at)) / 3600, 2) AS hours_to_resolution,
    satisfaction_score
FROM {{ ref('stg_shop__support_tickets') }}
