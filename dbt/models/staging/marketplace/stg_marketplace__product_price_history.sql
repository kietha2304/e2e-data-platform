SELECT
    price_change_id,
    variant_id,
    old_price,
    new_price,
    reason,
    changed_at
FROM {{ source('silver_marketplace', 'product_price_history') }}
WHERE NOT _is_deleted
