SELECT
    payment_method_id,
    market_code,
    method_type,
    name AS payment_method_name,
    fee_rate,
    method_type = 'cod' AS is_cod,
    is_active
FROM {{ ref('stg_marketplace__payment_methods') }}
ORDER BY market_code, payment_method_id
