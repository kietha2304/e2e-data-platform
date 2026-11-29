SELECT
    v.variant_id,
    v.product_id,
    p.shop_id,
    v.sku,
    v.variant_name,
    v.original_price,
    v.price,
    ROUND(1 - v.price / v.original_price, 4) AS discount_rate,
    v.is_active,
    v.created_at
FROM {{ ref('stg_marketplace__product_variants') }} AS v
INNER JOIN {{ ref('stg_marketplace__products') }} AS p ON p.product_id = v.product_id
ORDER BY p.shop_id, v.product_id, v.variant_id
