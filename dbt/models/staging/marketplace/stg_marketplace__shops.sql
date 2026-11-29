SELECT
    shop_id,
    owner_user_id,
    market_code,
    shop_name,
    shop_type,
    status AS shop_status,
    is_cross_border,
    ships_from_country,
    fulfilment_type,
    in_free_shipping_programme,
    in_cashback_programme,
    rating_average,
    rating_count,
    follower_count,
    wallet_balance,
    ad_credit_balance,
    joined_at,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'shops') }}
WHERE NOT _is_deleted
