SELECT
    shop_promotion_id,
    shop_id,
    promotion_type,
    name,
    starts_at,
    ends_at,
    status AS promotion_status,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'shop_promotions') }}
WHERE NOT _is_deleted
