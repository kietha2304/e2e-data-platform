-- Advertising per market, kind of campaign and day. The spend is the platform's ad revenue.
SELECT
    market_code,
    stat_date,
    campaign_type,
    COUNT(DISTINCT shop_id) AS advertisers,
    SUM(impressions) AS impressions,
    SUM(clicks) AS clicks,
    SUM(orders) AS orders,
    ROUND(SUM(spend_usd), 2) AS spend_usd,
    ROUND(SUM(sales_amount_usd), 2) AS sales_usd,
    ROUND(SUM(clicks) / NULLIF(SUM(impressions), 0), 4) AS click_through_rate,
    ROUND(SUM(orders) / NULLIF(SUM(clicks), 0), 4) AS conversion_rate,
    ROUND(SUM(spend_usd) / NULLIF(SUM(clicks), 0), 4) AS cost_per_click_usd,
    ROUND(SUM(sales_amount_usd) / NULLIF(SUM(spend_usd), 0), 2) AS return_on_ad_spend
FROM {{ ref('fct_ad_daily') }}
GROUP BY market_code, stat_date, campaign_type
ORDER BY market_code, stat_date, campaign_type
