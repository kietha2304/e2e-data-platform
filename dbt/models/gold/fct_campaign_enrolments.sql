-- One row per variant a shop has enrolled in a platform campaign.
SELECT
    cp.campaign_product_id,
    cp.campaign_id,
    c.market_code,
    c.campaign_type,
    cp.variant_id,
    v.product_id,
    v.shop_id,
    cp.campaign_product_status,
    cp.campaign_product_status = 'approved' AS is_approved,
    cp.campaign_price,
    v.original_price AS list_price,
    ROUND(1 - cp.campaign_price / NULLIF(v.original_price, 0), 4) AS discount_rate,
    cp.campaign_stock,
    CAST(FROM_UTC_TIMESTAMP(cp.created_at, m.timezone) AS DATE) AS enrolment_date,
    cp.created_at AS enrolled_at
FROM {{ ref('stg_marketplace__campaign_products') }} AS cp
INNER JOIN {{ ref('dim_platform_campaigns') }} AS c ON c.campaign_id = cp.campaign_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = c.market_code
INNER JOIN {{ ref('dim_variants') }} AS v ON v.variant_id = cp.variant_id
ORDER BY cp.campaign_id, v.shop_id, cp.campaign_product_id
