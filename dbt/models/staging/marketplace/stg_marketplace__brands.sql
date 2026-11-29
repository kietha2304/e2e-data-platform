SELECT
    brand_id,
    name,
    is_authorised,
    is_active
FROM {{ source('silver_marketplace', 'brands') }}
WHERE NOT _is_deleted
