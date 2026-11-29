SELECT
    user_id,
    market_code,
    username,
    email,
    phone,
    full_name,
    signup_platform,
    signup_source,
    status AS user_status,
    is_seller,
    coin_balance,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'users') }}
WHERE NOT _is_deleted
