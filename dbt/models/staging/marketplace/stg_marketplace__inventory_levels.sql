SELECT
    inventory_level_id,
    variant_id,
    fulfilment_centre_id,
    quantity_on_hand,
    reorder_point,
    updated_at
FROM {{ source('silver_marketplace', 'inventory_levels') }}
WHERE NOT _is_deleted
