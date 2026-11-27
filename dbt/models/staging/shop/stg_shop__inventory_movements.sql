SELECT
    movement_id,
    product_id,
    warehouse_id,
    movement_type,
    quantity,
    order_item_id,
    purchase_order_item_id,
    created_at AS moved_at
FROM {{ source('silver_shop', 'inventory_movements') }}
WHERE NOT _is_deleted
