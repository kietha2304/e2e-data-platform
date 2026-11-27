SELECT
    address_id,
    customer_id,
    label,
    line1,
    city,
    postal_code,
    country_code,
    is_default
FROM {{ source('silver_shop', 'customer_addresses') }}
WHERE NOT _is_deleted
