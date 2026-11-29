SELECT
    affiliate_id,
    user_id,
    market_code,
    tier,
    main_channel,
    follower_count,
    affiliate_status,
    joined_at
FROM {{ ref('stg_marketplace__affiliates') }}
ORDER BY market_code, affiliate_id
