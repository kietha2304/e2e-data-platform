SELECT
    ad_campaign_id,
    shop_id,
    name,
    campaign_type,
    bidding_strategy,
    daily_budget,
    status AS ad_campaign_status,
    starts_at,
    ends_at,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'ad_campaigns') }}
WHERE NOT _is_deleted
