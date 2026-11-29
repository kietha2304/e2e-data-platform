-- One row per search term a search ad bids on.
SELECT
    k.ad_keyword_id,
    k.ad_id,
    a.ad_campaign_id,
    c.shop_id,
    c.market_code,
    a.product_id,
    LOWER(k.keyword) AS keyword,
    k.match_type,
    k.bid_amount,
    k.keyword_status,
    k.created_at
FROM {{ ref('stg_marketplace__ad_keywords') }} AS k
INNER JOIN {{ ref('stg_marketplace__ads') }} AS a ON a.ad_id = k.ad_id
INNER JOIN {{ ref('dim_ad_campaigns') }} AS c ON c.ad_campaign_id = a.ad_campaign_id
ORDER BY c.shop_id, k.ad_id, k.ad_keyword_id
