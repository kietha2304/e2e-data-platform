{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(stat_date)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_ad_daily', 'event': 'stat_date'}]
) %}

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
    CAST(SUM(sales_amount) / NULLIF(SUM(spend), 0) AS DECIMAL(10, 2)) AS return_on_ad_spend,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('fct_ad_daily') }}
{{ months_from(first_month, 'stat_date') }}
GROUP BY shop_id, stat_date, campaign_type
ORDER BY TRUNC(stat_date, 'MM'), shop_id, stat_date, campaign_type
