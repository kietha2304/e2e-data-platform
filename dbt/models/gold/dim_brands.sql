-- One row per brand, with how widely it is carried.
WITH carried AS (
    SELECT
        brand_id,
        COUNT(*) AS products,
        COUNT_IF(product_status = 'active') AS active_products,
        COUNT(DISTINCT CASE WHEN product_status = 'active' THEN shop_id END) AS shops
    FROM {{ ref('stg_marketplace__products') }}
    WHERE brand_id IS NOT NULL
    GROUP BY brand_id
)

SELECT
    b.brand_id,
    b.name AS brand_name,
    b.is_authorised,
    b.is_active,
    COALESCE(c.products, 0) AS products,
    COALESCE(c.active_products, 0) AS active_products,
    COALESCE(c.shops, 0) AS shops
FROM {{ ref('stg_marketplace__brands') }} AS b
LEFT JOIN carried AS c ON c.brand_id = b.brand_id
ORDER BY b.brand_id
