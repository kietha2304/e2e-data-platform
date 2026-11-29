SELECT
    cart_item_id,
    cart_id,
    variant_id,
    quantity,
    unit_price,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'cart_items') }}
WHERE NOT _is_deleted
