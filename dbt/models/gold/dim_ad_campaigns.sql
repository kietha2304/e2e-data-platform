WITH ads AS (
    SELECT ad_campaign_id, COUNT(*) AS ads, COUNT_IF(ad_status = 'active') AS active_ads
    FROM {{ ref('stg_marketplace__ads') }}
    GROUP BY ad_campaign_id
)

SELECT
    c.ad_campaign_id,
    c.shop_id,
    s.market_code,
    c.name AS ad_campaign_name,
    c.campaign_type,
    c.bidding_strategy,
    c.daily_budget,
    c.ad_campaign_status,
    c.starts_at,
    c.ends_at,
    COALESCE(a.ads, 0) AS ads,
    COALESCE(a.active_ads, 0) AS active_ads
FROM {{ ref('stg_marketplace__ad_campaigns') }} AS c
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = c.shop_id
LEFT JOIN ads AS a ON a.ad_campaign_id = c.ad_campaign_id
ORDER BY s.market_code, c.shop_id, c.ad_campaign_id
