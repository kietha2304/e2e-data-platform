-- A shop's advertising per day and kind of campaign.
SELECT
    shop_id,
    stat_date,
    campaign_type,
    CAST(SUM(impressions) AS BIGINT) AS impressions,
    CAST(SUM(clicks) AS BIGINT) AS clicks,
    CAST(SUM(spend) AS DECIMAL(16, 2)) AS spend,
    CAST(SUM(orders) AS INT) AS orders,
    CAST(SUM(items_sold) AS INT) AS items_sold,
    CAST(SUM(sales_amount) AS DECIMAL(16, 2)) AS sales_amount,
    CAST(SUM(clicks) / NULLIF(SUM(impressions), 0) AS DECIMAL(8, 4)) AS click_through_rate,
    CAST(SUM(spend) / NULLIF(SUM(clicks), 0) AS DECIMAL(16, 2)) AS cost_per_click,
    CAST(SUM(sales_amount) / NULLIF(SUM(spend), 0) AS DECIMAL(10, 2)) AS return_on_ad_spend
FROM {{ ref('fct_ad_daily') }}
GROUP BY shop_id, stat_date, campaign_type
ORDER BY shop_id, stat_date, campaign_type
