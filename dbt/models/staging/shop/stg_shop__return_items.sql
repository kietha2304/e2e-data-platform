SELECT
    return_item_id,
    return_id,
    order_item_id,
    quantity,
    condition
FROM {{ source('silver_shop', 'return_items') }}
WHERE NOT _is_deleted
