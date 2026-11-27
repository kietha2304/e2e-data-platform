-- A line disappears from the source when the customer removes it, and when its
-- cart is purged. fct_carts tells the two apart by comparing deleted_at with the
-- cart's purged_at.
SELECT
    cart_item_id,
    cart_id,
    product_id,
    quantity,
    unit_price,
    quantity * unit_price AS line_amount,
    created_at,
    _is_deleted AS is_deleted,
    CASE WHEN _is_deleted THEN _source_changed_at END AS deleted_at
FROM {{ source('silver_shop', 'cart_items') }}
