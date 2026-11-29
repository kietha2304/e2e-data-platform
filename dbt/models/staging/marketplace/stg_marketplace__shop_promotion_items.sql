SELECT
    shop_promotion_item_id,
    shop_promotion_id,
    variant_id,
    promotion_price,
    purchase_limit,
    created_at
FROM {{ source('silver_marketplace', 'shop_promotion_items') }}
WHERE NOT _is_deleted
