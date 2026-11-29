SELECT
    category_id,
    parent_category_id,
    level,
    name,
    is_active
FROM {{ source('silver_marketplace', 'categories') }}
WHERE NOT _is_deleted
