SELECT
    warehouse_id,
    code AS warehouse_code,
    name AS warehouse_name,
    city,
    country_code,
    is_active
FROM {{ source('silver_shop', 'warehouses') }}
WHERE NOT _is_deleted
