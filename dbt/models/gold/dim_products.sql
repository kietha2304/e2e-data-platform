WITH variants AS (
    SELECT
        product_id,
        COUNT(*) AS variant_count,
        MIN(price) AS min_price,
        MAX(price) AS max_price
    FROM {{ ref('stg_marketplace__product_variants') }}
    WHERE is_active
    GROUP BY product_id
)

SELECT
    p.product_id,
    p.shop_id,
    s.market_code,
    p.category_id,
    c.category_name,
    c.level2_category_id,
    c.level2_category_name,
    c.level1_category_id,
    c.level1_category_name,
    p.brand_id,
    b.name AS brand_name,
    COALESCE(b.is_authorised, FALSE) AS is_authorised_brand,
    p.title AS product_title,
    p.condition,
    p.product_status,
    p.days_to_ship,
    p.is_pre_order,
    p.weight_grams,
    COALESCE(v.variant_count, 0) AS variant_count,
    v.min_price,
    v.max_price,
    p.listed_at,
    p.created_at
FROM {{ ref('stg_marketplace__products') }} AS p
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = p.shop_id
LEFT JOIN {{ ref('dim_categories') }} AS c ON c.category_id = p.category_id
LEFT JOIN {{ ref('stg_marketplace__brands') }} AS b ON b.brand_id = p.brand_id
LEFT JOIN variants AS v ON v.product_id = p.product_id
ORDER BY p.shop_id, p.product_id
