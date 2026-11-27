SELECT
    category_id,
    parent_category_id,
    name AS category_name,
    is_active
FROM {{ source('silver_shop', 'categories') }}
WHERE NOT _is_deleted
