SELECT
    carrier_id,
    name AS carrier_name,
    service_level,
    delivery_days AS promised_delivery_days,
    is_active
FROM {{ source('silver_shop', 'carriers') }}
WHERE NOT _is_deleted
