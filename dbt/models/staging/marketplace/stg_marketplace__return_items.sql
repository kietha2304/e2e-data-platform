SELECT
    return_item_id,
    return_id,
    order_item_id,
    quantity,
    created_at
FROM {{ source('silver_marketplace', 'return_items') }}
WHERE NOT _is_deleted
