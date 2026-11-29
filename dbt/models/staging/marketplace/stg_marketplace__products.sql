SELECT
    product_id,
    shop_id,
    category_id,
    brand_id,
    title,
    condition,
    status AS product_status,
    days_to_ship,
    is_pre_order,
    weight_grams,
    listed_at,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'products') }}
WHERE NOT _is_deleted
