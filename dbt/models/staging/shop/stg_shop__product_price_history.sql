SELECT
    price_change_id,
    product_id,
    old_price,
    new_price,
    changed_at
FROM {{ source('silver_shop', 'product_price_history') }}
WHERE NOT _is_deleted
