WITH enrolled AS (
    SELECT
        cp.campaign_id,
        COUNT(*) AS enrolled_variants,
        COUNT(DISTINCT p.shop_id) AS enrolled_shops
    FROM {{ ref('stg_marketplace__campaign_products') }} AS cp
    INNER JOIN {{ ref('dim_variants') }} AS p ON p.variant_id = cp.variant_id
    WHERE cp.campaign_product_status = 'approved'
    GROUP BY cp.campaign_id
)

SELECT
    c.campaign_id,
    c.market_code,
    c.name AS campaign_name,
    c.campaign_type,
    c.starts_at,
    c.ends_at,
    CAST(FROM_UTC_TIMESTAMP(c.starts_at, m.timezone) AS DATE) AS start_date,
    CAST(FROM_UTC_TIMESTAMP(c.ends_at, m.timezone) AS DATE) AS end_date,
    COALESCE(e.enrolled_variants, 0) AS enrolled_variants,
    COALESCE(e.enrolled_shops, 0) AS enrolled_shops
FROM {{ ref('stg_marketplace__platform_campaigns') }} AS c
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = c.market_code
LEFT JOIN enrolled AS e ON e.campaign_id = c.campaign_id
ORDER BY c.market_code, c.starts_at
