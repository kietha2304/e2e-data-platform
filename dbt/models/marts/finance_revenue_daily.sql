{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(date_day)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_settlements', 'event': 'release_date'},
     {'fact': 'fct_ad_daily', 'event': 'stat_date'}]
) %}

-- What the platform earned per market and day, by kind: commission, service
-- fees and payment fees on the orders settled that day, and advertising.
WITH fees AS (
    SELECT
        market_code,
        release_date AS date_day,
        COUNT(*) AS settled_orders,
        SUM(items_amount_usd) AS settled_gmv_usd,
        SUM(commission_fee_usd) AS commission_usd,
        SUM(service_fee_usd) AS service_fee_usd,
        SUM(transaction_fee_usd) AS transaction_fee_usd,
        SUM(escrow_amount_usd) AS paid_to_sellers_usd
    FROM {{ ref('fct_settlements') }}
    {{ months_from(first_month, 'release_date') }}
    GROUP BY market_code, release_date
),

ads AS (
    SELECT market_code, stat_date AS date_day, SUM(spend_usd) AS ad_revenue_usd
    FROM {{ ref('fct_ad_daily') }}
    {{ months_from(first_month, 'stat_date') }}
    GROUP BY market_code, stat_date
)

SELECT
    COALESCE(f.market_code, a.market_code) AS market_code,
    COALESCE(f.date_day, a.date_day) AS date_day,
    COALESCE(f.settled_orders, 0) AS settled_orders,
    ROUND(COALESCE(f.settled_gmv_usd, 0), 2) AS settled_gmv_usd,
    ROUND(COALESCE(f.commission_usd, 0), 2) AS commission_usd,
    ROUND(COALESCE(f.service_fee_usd, 0), 2) AS service_fee_usd,
    ROUND(COALESCE(f.transaction_fee_usd, 0), 2) AS transaction_fee_usd,
    ROUND(COALESCE(a.ad_revenue_usd, 0), 2) AS ad_revenue_usd,
    ROUND(COALESCE(f.commission_usd, 0) + COALESCE(f.service_fee_usd, 0) + COALESCE(f.transaction_fee_usd, 0) + COALESCE(a.ad_revenue_usd, 0), 2) AS revenue_usd,
    ROUND(COALESCE(f.paid_to_sellers_usd, 0), 2) AS paid_to_sellers_usd,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM fees AS f
FULL OUTER JOIN ads AS a ON a.market_code = f.market_code AND a.date_day = f.date_day
ORDER BY TRUNC(COALESCE(f.date_day, a.date_day), 'MM'), market_code, date_day
