SELECT
    live_session_id,
    shop_id,
    title,
    started_at,
    ended_at,
    peak_viewers,
    total_viewers,
    likes,
    comments,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'live_sessions') }}
WHERE NOT _is_deleted
