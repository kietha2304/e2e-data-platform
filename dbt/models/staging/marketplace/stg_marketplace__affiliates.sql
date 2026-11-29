SELECT
    affiliate_id,
    user_id,
    market_code,
    tier,
    main_channel,
    follower_count,
    status AS affiliate_status,
    joined_at,
    updated_at
FROM {{ source('silver_marketplace', 'affiliates') }}
WHERE NOT _is_deleted
