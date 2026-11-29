SELECT
    movement_id,
    variant_id,
    fulfilment_centre_id,
    movement_type,
    quantity,
    order_item_id,
    created_at
FROM {{ source('silver_marketplace', 'inventory_movements') }}
WHERE NOT _is_deleted
