SELECT
    ad_id,
    ad_campaign_id,
    product_id,
    status AS ad_status,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'ads') }}
WHERE NOT _is_deleted
