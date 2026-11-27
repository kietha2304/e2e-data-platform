SELECT
    p.product_id,
    p.sku,
    p.product_name,
    p.category_id,
    c.category_name,
    c.department_name,
    p.brand_id,
    b.brand_name,
    p.supplier_id,
    s.supplier_name,
    p.list_price,
    p.unit_cost,
    p.list_price - p.unit_cost AS list_margin,
    ROUND((p.list_price - p.unit_cost) / NULLIF(p.list_price, 0), 4) AS list_margin_rate,
    p.is_active,
    p.listed_at
FROM {{ ref('stg_shop__products') }} AS p
LEFT JOIN {{ ref('dim_categories') }} AS c
    ON c.category_id = p.category_id
LEFT JOIN {{ ref('stg_shop__brands') }} AS b
    ON b.brand_id = p.brand_id
LEFT JOIN {{ ref('stg_shop__suppliers') }} AS s
    ON s.supplier_id = p.supplier_id
