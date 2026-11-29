SELECT
    follow_id,
    user_id,
    shop_id,
    is_active,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'shop_follows') }}
WHERE NOT _is_deleted
