SELECT
    carrier_id,
    carrier_name,
    service_level,
    promised_delivery_days,
    is_active
FROM {{ ref('stg_shop__carriers') }}
