SELECT
    promotion_id,
    promotion_code,
    description,
    discount_type,
    discount_value,
    min_order_amount,
    starts_on,
    ends_on,
    DATEDIFF(ends_on, starts_on) + 1 AS duration_days,
    is_active
FROM {{ ref('stg_shop__promotions') }}
