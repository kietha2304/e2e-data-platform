SELECT
    campaign_id,
    market_code,
    name,
    campaign_type,
    starts_at,
    ends_at,
    created_at
FROM {{ source('silver_marketplace', 'platform_campaigns') }}
WHERE NOT _is_deleted
