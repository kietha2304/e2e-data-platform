-- Stock on hand now: one row per variant and place.
SELECT
    l.inventory_level_id,
    l.variant_id,
    v.product_id,
    v.shop_id,
    l.fulfilment_centre_id,
    CASE WHEN l.fulfilment_centre_id IS NULL THEN 'seller' ELSE 'fulfilment_centre' END AS held_by,
    l.quantity_on_hand,
    l.reorder_point,
    CASE
        WHEN l.quantity_on_hand = 0 THEN 'out_of_stock'
        WHEN l.quantity_on_hand <= l.reorder_point THEN 'low_stock'
        ELSE 'in_stock'
    END AS stock_status,
    l.quantity_on_hand * v.price AS stock_value_at_price,
    l.updated_at
FROM {{ ref('stg_marketplace__inventory_levels') }} AS l
LEFT JOIN {{ ref('dim_variants') }} AS v ON v.variant_id = l.variant_id
ORDER BY v.shop_id, v.product_id, l.variant_id
