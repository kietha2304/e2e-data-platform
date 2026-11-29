SELECT
    penalty_id,
    shop_id,
    violation_type,
    points,
    order_id,
    product_id,
    quarter,
    issued_at
FROM {{ source('silver_marketplace', 'shop_penalty_points') }}
WHERE NOT _is_deleted
