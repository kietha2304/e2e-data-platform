SELECT
    order_item_id,
    order_id,
    product_id,
    quantity,
    unit_price,
    discount_amount,
    quantity * unit_price AS gross_amount,
    quantity * unit_price - discount_amount AS net_amount
FROM {{ source('silver_shop', 'order_items') }}
WHERE NOT _is_deleted
