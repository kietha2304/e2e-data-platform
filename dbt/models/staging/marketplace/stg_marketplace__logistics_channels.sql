SELECT
    logistics_channel_id,
    market_code,
    carrier_name,
    service_level,
    supports_cod,
    is_platform_owned,
    min_days,
    max_days,
    is_active
FROM {{ source('silver_marketplace', 'logistics_channels') }}
WHERE NOT _is_deleted
