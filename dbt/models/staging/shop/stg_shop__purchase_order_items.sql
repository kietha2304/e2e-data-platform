SELECT
    purchase_order_item_id,
    purchase_order_id,
    product_id,
    quantity_ordered,
    quantity_received,
    unit_cost
FROM {{ source('silver_shop', 'purchase_order_items') }}
WHERE NOT _is_deleted
