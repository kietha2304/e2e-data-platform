SELECT
    product_id,
    sku,
    name AS product_name,
    category_id,
    brand_id,
    supplier_id,
    unit_price AS list_price,
    unit_cost,
    is_active,
    created_at AS listed_at
FROM {{ source('silver_shop', 'products') }}
WHERE NOT _is_deleted
