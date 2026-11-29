SELECT
    campaign_product_id,
    campaign_id,
    variant_id,
    campaign_price,
    campaign_stock,
    status AS campaign_product_status,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'campaign_products') }}
WHERE NOT _is_deleted
