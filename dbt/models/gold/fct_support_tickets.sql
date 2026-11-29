-- One row per request to the marketplace's support team.
SELECT
    t.ticket_id,
    t.requester_type,
    t.user_id,
    t.shop_id,
    t.order_id,
    u.market_code,
    t.category AS ticket_category,
    t.priority,
    t.channel AS contact_channel,
    t.ticket_status,
    t.ticket_status IN ('resolved', 'closed') AS is_resolved,
    t.satisfaction_score,
    CAST(FROM_UTC_TIMESTAMP(t.created_at, m.timezone) AS DATE) AS open_date,
    t.created_at AS opened_at,
    t.first_response_at,
    t.resolved_at,
    ROUND((UNIX_TIMESTAMP(t.first_response_at) - UNIX_TIMESTAMP(t.created_at)) / 3600, 2) AS hours_to_first_response,
    ROUND((UNIX_TIMESTAMP(t.resolved_at) - UNIX_TIMESTAMP(t.created_at)) / 3600, 2) AS hours_to_resolution
FROM {{ ref('stg_marketplace__support_tickets') }} AS t
INNER JOIN {{ ref('stg_marketplace__users') }} AS u ON u.user_id = t.user_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = u.market_code
ORDER BY u.market_code, t.created_at
