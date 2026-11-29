SELECT
    cart_id,
    user_id,
    platform,
    status AS cart_status,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'carts') }}
WHERE NOT _is_deleted
