{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(order_date)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_orders', 'event': 'order_date'},
     {'silver': 'returns', 'through': 'orders', 'key': 'order_id', 'event': 'ordered_at'},
     {'silver': 'return_items', 'through': 'order_items', 'key': 'order_item_id', 'event': 'created_at'}],
    copies=[{'from': 'dim_products', 'key': 'product_id', 'columns': ['category_id', 'level1_category_id'], 'event': 'order_date'}]
) %}

-- One row per order line.
WITH returned AS (
    SELECT ri.order_item_id, SUM(ri.quantity) AS returned_quantity
    FROM {{ ref('stg_marketplace__return_items') }} AS ri
    INNER JOIN {{ ref('stg_marketplace__returns') }} AS r ON r.return_id = ri.return_id
    WHERE r.return_status = 'refunded'
    GROUP BY ri.order_item_id
)

SELECT
    i.order_item_id,
    i.order_id,
    o.user_id,
    o.shop_id,
    o.market_code,
    o.currency_code,
    i.product_id,
    i.variant_id,
    p.category_id,
    p.level1_category_id,
    o.order_date,
    o.ordered_at,
    o.order_status,
    o.is_confirmed,
    o.is_cancelled,
    o.is_completed,
    o.order_source,
    i.quantity,
    i.original_price,
    i.unit_price,
    i.unit_price * i.quantity AS line_amount,
    (i.original_price - i.unit_price) * i.quantity AS seller_discount_amount,
    i.price_source,
    i.campaign_id,
    i.ad_click_id,
    i.ad_click_id IS NOT NULL AS is_ad_attributed,
    i.live_session_id,
    COALESCE(r.returned_quantity, 0) AS returned_quantity,
    o.usd_rate,
    ROUND(i.unit_price * i.quantity * o.usd_rate, 2) AS line_amount_usd,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('stg_marketplace__order_items') }} AS i
INNER JOIN {{ ref('fct_orders') }} AS o ON o.order_id = i.order_id
LEFT JOIN {{ ref('dim_products') }} AS p ON p.product_id = i.product_id
LEFT JOIN returned AS r ON r.order_item_id = i.order_item_id
{{ months_from(first_month, 'o.order_date') }}
ORDER BY TRUNC(o.order_date, 'MM'), o.market_code, o.shop_id, o.order_date
