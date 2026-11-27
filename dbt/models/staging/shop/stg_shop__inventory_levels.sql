SELECT
    product_id,
    warehouse_id,
    quantity_on_hand,
    quantity_reserved,
    reorder_point,
    reorder_quantity,
    updated_at
FROM {{ source('silver_shop', 'inventory_levels') }}
WHERE NOT _is_deleted
