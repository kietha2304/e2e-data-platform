{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(activity_date)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_order_items', 'event': 'order_date'},
     {'fact': 'fct_product_traffic_daily', 'event': 'traffic_date'}],
    copies=[{'from': 'dim_products', 'key': 'product_id', 'columns': ['product_title'], 'event': 'activity_date'}]
) %}

-- A shop's products per day: what sold and how many buyers looked. A product
-- has a row for every day it was sold or viewed.
WITH sales AS (
    SELECT
        shop_id,
        product_id,
        order_date AS activity_date,
        SUM(quantity) AS units_sold,
        SUM(line_amount) AS sales_amount,
        COUNT(DISTINCT order_id) AS orders
    FROM {{ ref('fct_order_items') }}
    WHERE is_confirmed AND NOT is_cancelled
    {{ months_from(first_month, 'order_date', prefix='AND') }}
    GROUP BY shop_id, product_id, order_date
),

traffic AS (
    SELECT shop_id, product_id, traffic_date AS activity_date, page_views, unique_visitors, add_to_carts
    FROM {{ ref('fct_product_traffic_daily') }}
    {{ months_from(first_month, 'traffic_date') }}
),

joined AS (
    SELECT
        COALESCE(s.shop_id, t.shop_id) AS shop_id,
        COALESCE(s.product_id, t.product_id) AS product_id,
        COALESCE(s.activity_date, t.activity_date) AS activity_date,
        COALESCE(s.units_sold, 0) AS units_sold,
        COALESCE(s.sales_amount, 0) AS sales_amount,
        COALESCE(s.orders, 0) AS orders,
        COALESCE(t.page_views, 0) AS page_views,
        COALESCE(t.unique_visitors, 0) AS unique_visitors,
        COALESCE(t.add_to_carts, 0) AS add_to_carts
    FROM sales AS s
    FULL OUTER JOIN traffic AS t
        ON t.shop_id = s.shop_id AND t.product_id = s.product_id AND t.activity_date = s.activity_date
)

SELECT
    j.shop_id,
    j.product_id,
    j.activity_date,
    COALESCE(p.product_title, CONCAT('Product ', CAST(j.product_id AS STRING))) AS product_title,
    CAST(j.units_sold AS INT) AS units_sold,
    CAST(j.sales_amount AS DECIMAL(16, 2)) AS sales_amount,
    CAST(j.orders AS INT) AS orders,
    CAST(j.page_views AS INT) AS page_views,
    CAST(j.unique_visitors AS INT) AS unique_visitors,
    CAST(j.add_to_carts AS INT) AS add_to_carts,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM joined AS j
LEFT JOIN {{ ref('dim_products') }} AS p ON p.product_id = j.product_id
ORDER BY TRUNC(j.activity_date, 'MM'), j.shop_id, j.activity_date, j.product_id
