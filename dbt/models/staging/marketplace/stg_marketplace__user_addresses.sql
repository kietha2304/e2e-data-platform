SELECT
    address_id,
    user_id,
    label,
    recipient_name,
    phone,
    line1,
    district,
    city,
    postal_code,
    market_code,
    is_default,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'user_addresses') }}
WHERE NOT _is_deleted
