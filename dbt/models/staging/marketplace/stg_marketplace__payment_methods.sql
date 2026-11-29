SELECT
    payment_method_id,
    market_code,
    method_type,
    name,
    fee_rate,
    is_active
FROM {{ source('silver_marketplace', 'payment_methods') }}
WHERE NOT _is_deleted
