SELECT
    checkout_id,
    user_id,
    cart_id,
    market_code,
    platform,
    payment_method_id,
    currency_code,
    order_count,
    total_amount,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'checkouts') }}
WHERE NOT _is_deleted
