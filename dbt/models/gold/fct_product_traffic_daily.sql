{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(traffic_date)']) }}
{% set first_month = first_month_to_replace(
    [{'silver': 'product_daily_traffic', 'event': 'traffic_date'}],
    copies=[{'from': 'dim_products', 'key': 'product_id', 'columns': ['category_id', 'level1_category_id'], 'event': 'traffic_date'}]
) %}

-- How many buyers saw and looked at each product per day.
SELECT
    t.product_id,
    t.traffic_date,
    p.shop_id,
    p.market_code,
    p.category_id,
    p.level1_category_id,
    t.impressions,
    t.page_views,
    t.unique_visitors,
    t.add_to_carts,
    t.likes,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('stg_marketplace__product_daily_traffic') }} AS t
INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = t.product_id
{{ months_from(first_month, 't.traffic_date') }}
ORDER BY TRUNC(t.traffic_date, 'MM'), p.market_code, p.shop_id, t.traffic_date
