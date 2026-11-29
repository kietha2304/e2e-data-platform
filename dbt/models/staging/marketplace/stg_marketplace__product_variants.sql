SELECT
    variant_id,
    product_id,
    sku,
    variant_name,
    original_price,
    price,
    is_active,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'product_variants') }}
WHERE NOT _is_deleted
