SELECT
    brand_id,
    name AS brand_name,
    is_active
FROM {{ source('silver_shop', 'brands') }}
WHERE NOT _is_deleted
