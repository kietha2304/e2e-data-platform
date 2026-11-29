{{ config(partition_by=['months(traffic_date)']) }}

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
    t.likes
FROM {{ ref('stg_marketplace__product_daily_traffic') }} AS t
INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = t.product_id
ORDER BY CAST(DATE_TRUNC('month', t.traffic_date) AS DATE), p.market_code, p.shop_id, t.traffic_date
