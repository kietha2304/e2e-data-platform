{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(date_day)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_orders', 'event': 'order_date'},
     {'fact': 'fct_settlements', 'event': 'release_date'},
     {'fact': 'fct_ad_daily', 'event': 'stat_date'}]
) %}

-- The marketplace's headline numbers per market and day. Amounts are in US
-- dollars so that markets can be added up.
WITH orders AS (
    SELECT
        market_code,
        order_date,
        COUNT(*) AS orders,
        COUNT_IF(is_cancelled) AS cancelled_orders,
        COUNT_IF(is_completed) AS completed_orders,
        COUNT(DISTINCT user_id) AS buyers,
        COUNT_IF(is_first_order) AS new_buyers,
        COUNT(DISTINCT shop_id) AS selling_shops,
        COUNT_IF(is_cod) AS cod_orders,
        SUM(total_quantity) AS units,
        SUM(items_amount_usd) AS gmv_usd,
        SUM(CASE WHEN NOT is_cancelled THEN items_amount_usd ELSE 0 END) AS net_gmv_usd
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed
    {{ months_from(first_month, 'order_date', prefix='AND') }}
    GROUP BY market_code, order_date
),

fees AS (
    SELECT market_code, release_date, SUM(platform_fee_amount_usd) AS fee_revenue_usd
    FROM {{ ref('fct_settlements') }}
    {{ months_from(first_month, 'release_date') }}
    GROUP BY market_code, release_date
),

ads AS (
    SELECT market_code, stat_date, SUM(spend_usd) AS ad_revenue_usd
    FROM {{ ref('fct_ad_daily') }}
    {{ months_from(first_month, 'stat_date') }}
    GROUP BY market_code, stat_date
)

SELECT
    o.market_code,
    o.order_date AS date_day,
    o.orders,
    o.cancelled_orders,
    o.completed_orders,
    ROUND(o.cancelled_orders / o.orders, 4) AS cancellation_rate,
    o.buyers,
    o.new_buyers,
    o.selling_shops,
    o.units,
    ROUND(o.gmv_usd, 2) AS gmv_usd,
    ROUND(o.net_gmv_usd, 2) AS net_gmv_usd,
    ROUND(o.gmv_usd / o.orders, 2) AS average_order_value_usd,
    ROUND(o.cod_orders / o.orders, 4) AS cod_share,
    ROUND(COALESCE(f.fee_revenue_usd, 0), 2) AS fee_revenue_usd,
    ROUND(COALESCE(a.ad_revenue_usd, 0), 2) AS ad_revenue_usd,
    ROUND(COALESCE(f.fee_revenue_usd, 0) + COALESCE(a.ad_revenue_usd, 0), 2) AS revenue_usd,
    d.is_double_day,
    d.is_payday_period,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM orders AS o
LEFT JOIN fees AS f ON f.market_code = o.market_code AND f.release_date = o.order_date
LEFT JOIN ads AS a ON a.market_code = o.market_code AND a.stat_date = o.order_date
LEFT JOIN {{ ref('dim_dates') }} AS d ON d.date_day = o.order_date
ORDER BY TRUNC(o.order_date, 'MM'), o.market_code, o.order_date
