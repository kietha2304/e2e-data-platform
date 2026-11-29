SELECT
    shop_staff_id,
    shop_id,
    user_id,
    role,
    is_active,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'shop_staff') }}
WHERE NOT _is_deleted
