SELECT
    promotion_id,
    code AS promotion_code,
    description,
    discount_type,
    discount_value,
    min_order_amount,
    starts_on,
    ends_on,
    is_active
FROM {{ source('silver_shop', 'promotions') }}
WHERE NOT _is_deleted
