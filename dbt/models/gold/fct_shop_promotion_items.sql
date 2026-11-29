-- One row per variant in a shop promotion.
SELECT
    i.shop_promotion_item_id,
    i.shop_promotion_id,
    p.shop_id,
    p.market_code,
    p.promotion_type,
    p.promotion_status,
    i.variant_id,
    v.product_id,
    i.promotion_price,
    v.original_price AS list_price,
    ROUND(1 - i.promotion_price / NULLIF(v.original_price, 0), 4) AS discount_rate,
    i.purchase_limit,
    p.start_date,
    p.end_date,
    i.created_at AS added_at
FROM {{ ref('stg_marketplace__shop_promotion_items') }} AS i
INNER JOIN {{ ref('dim_shop_promotions') }} AS p ON p.shop_promotion_id = i.shop_promotion_id
INNER JOIN {{ ref('dim_variants') }} AS v ON v.variant_id = i.variant_id
ORDER BY p.shop_id, i.shop_promotion_id, i.shop_promotion_item_id
