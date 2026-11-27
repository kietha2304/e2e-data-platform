-- Current stock of each product in each warehouse.
SELECT
    CONCAT(l.product_id, '-', l.warehouse_id) AS inventory_level_key,
    l.product_id,
    l.warehouse_id,
    l.quantity_on_hand,
    l.quantity_reserved,
    l.quantity_on_hand - l.quantity_reserved AS quantity_available,
    l.reorder_point,
    l.reorder_quantity,
    p.unit_cost,
    l.quantity_on_hand * p.unit_cost AS stock_value,
    l.quantity_on_hand = 0 AS is_out_of_stock,
    l.quantity_on_hand <= l.reorder_point AS is_below_reorder_point,
    l.updated_at AS last_changed_at
FROM {{ ref('stg_shop__inventory_levels') }} AS l
LEFT JOIN {{ ref('stg_shop__products') }} AS p ON p.product_id = l.product_id
