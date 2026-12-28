{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(stat_date)']) }}
{% set first_month = first_month_to_replace(
    [{'silver': 'ad_daily_stats', 'event': 'stat_date'},
     {'silver': 'exchange_rates', 'event': 'rate_date'}],
    copies=[{'from': 'dim_ad_campaigns', 'key': 'ad_campaign_id', 'columns': ['campaign_type'], 'event': 'stat_date'}],
    reference=['markets']
) %}

-- What each ad did per day and placement.
SELECT
    d.ad_id,
    d.stat_date,
    d.placement,
    a.ad_campaign_id,
    a.product_id,
    c.shop_id,
    c.market_code,
    m.currency_code,
    c.campaign_type,
    d.impressions,
    d.clicks,
    d.spend,
    d.orders,
    d.items_sold,
    d.sales_amount,
    ROUND(d.spend * x.usd_rate, 2) AS spend_usd,
    ROUND(d.sales_amount * x.usd_rate, 2) AS sales_amount_usd,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('stg_marketplace__ad_daily_stats') }} AS d
INNER JOIN {{ ref('stg_marketplace__ads') }} AS a ON a.ad_id = d.ad_id
INNER JOIN {{ ref('dim_ad_campaigns') }} AS c ON c.ad_campaign_id = a.ad_campaign_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = c.market_code
LEFT JOIN {{ ref('dim_exchange_rates') }} AS x ON x.currency_code = m.currency_code AND x.date_day = d.stat_date
{{ months_from(first_month, 'd.stat_date') }}
ORDER BY TRUNC(d.stat_date, 'MM'), c.market_code, c.shop_id, d.stat_date
