{{ config(partition_by=['months(click_date)']) }}

-- One row per paid click on an ad.
SELECT
    k.ad_click_id,
    k.ad_id,
    k.ad_keyword_id,
    a.ad_campaign_id,
    a.product_id,
    c.shop_id,
    c.market_code,
    c.campaign_type,
    k.user_id,
    k.placement,
    k.cost,
    CAST(FROM_UTC_TIMESTAMP(k.clicked_at, m.timezone) AS DATE) AS click_date,
    k.clicked_at
FROM {{ ref('stg_marketplace__ad_clicks') }} AS k
INNER JOIN {{ ref('stg_marketplace__ads') }} AS a ON a.ad_id = k.ad_id
INNER JOIN {{ ref('dim_ad_campaigns') }} AS c ON c.ad_campaign_id = a.ad_campaign_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = c.market_code
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(k.clicked_at, m.timezone) AS DATE)) AS DATE), c.market_code, c.shop_id, CAST(FROM_UTC_TIMESTAMP(k.clicked_at, m.timezone) AS DATE)
