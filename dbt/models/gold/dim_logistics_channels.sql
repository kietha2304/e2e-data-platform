SELECT
    logistics_channel_id,
    market_code,
    carrier_name,
    service_level,
    CONCAT(carrier_name, ' ', service_level) AS channel_name,
    supports_cod,
    is_platform_owned,
    min_days,
    max_days,
    is_active
FROM {{ ref('stg_marketplace__logistics_channels') }}
ORDER BY market_code, logistics_channel_id
