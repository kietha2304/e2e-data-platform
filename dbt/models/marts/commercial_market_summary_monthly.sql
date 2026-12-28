{{ config(tags=['daily']) }}

-- Each market per month: sales, the people and shops behind them, and what the platform earned.
WITH orders AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('month', order_date) AS DATE) AS month_start,
        COUNT(*) AS orders,
        COUNT(DISTINCT user_id) AS buyers,
        COUNT(DISTINCT shop_id) AS selling_shops,
        SUM(items_amount_usd) AS gmv_usd,
        SUM(CASE WHEN NOT is_cancelled THEN items_amount_usd ELSE 0 END) AS net_gmv_usd
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed
    GROUP BY market_code, CAST(DATE_TRUNC('month', order_date) AS DATE)
),

fees AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('month', release_date) AS DATE) AS month_start,
        SUM(commission_fee_usd) AS commission_usd,
        SUM(service_fee_usd) AS service_fee_usd,
        SUM(transaction_fee_usd) AS transaction_fee_usd,
        SUM(items_amount_usd) AS settled_gmv_usd
    FROM {{ ref('fct_settlements') }}
    GROUP BY market_code, CAST(DATE_TRUNC('month', release_date) AS DATE)
),

ads AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('month', stat_date) AS DATE) AS month_start,
        SUM(spend_usd) AS ad_revenue_usd,
        COUNT(DISTINCT shop_id) AS advertisers
    FROM {{ ref('fct_ad_daily') }}
    WHERE spend > 0
    GROUP BY market_code, CAST(DATE_TRUNC('month', stat_date) AS DATE)
),

new_users AS (
    SELECT market_code, signup_month AS month_start, COUNT(*) AS new_users
    FROM {{ ref('dim_users') }}
    GROUP BY market_code, signup_month
),

new_shops AS (
    SELECT market_code, joined_month AS month_start, COUNT(*) AS new_shops
    FROM {{ ref('dim_shops') }}
    GROUP BY market_code, joined_month
)

SELECT
    o.market_code,
    o.month_start,
    o.orders,
    o.buyers,
    o.selling_shops,
    COALESCE(u.new_users, 0) AS new_users,
    COALESCE(s.new_shops, 0) AS new_shops,
    ROUND(o.gmv_usd, 2) AS gmv_usd,
    ROUND(o.net_gmv_usd, 2) AS net_gmv_usd,
    ROUND(COALESCE(f.commission_usd, 0), 2) AS commission_usd,
    ROUND(COALESCE(f.service_fee_usd, 0), 2) AS service_fee_usd,
    ROUND(COALESCE(f.transaction_fee_usd, 0), 2) AS transaction_fee_usd,
    ROUND(COALESCE(a.ad_revenue_usd, 0), 2) AS ad_revenue_usd,
    COALESCE(a.advertisers, 0) AS advertisers,
    ROUND(COALESCE(f.commission_usd, 0) + COALESCE(f.service_fee_usd, 0) + COALESCE(f.transaction_fee_usd, 0) + COALESCE(a.ad_revenue_usd, 0), 2) AS revenue_usd,
    -- What the platform keeps of each dollar sold: fees on settled sales, plus advertising on all sales.
    ROUND(
        (COALESCE(f.commission_usd, 0) + COALESCE(f.service_fee_usd, 0) + COALESCE(f.transaction_fee_usd, 0)) / NULLIF(f.settled_gmv_usd, 0)
        + COALESCE(a.ad_revenue_usd, 0) / NULLIF(o.net_gmv_usd, 0),
        4
    ) AS take_rate
FROM orders AS o
LEFT JOIN fees AS f ON f.market_code = o.market_code AND f.month_start = o.month_start
LEFT JOIN ads AS a ON a.market_code = o.market_code AND a.month_start = o.month_start
LEFT JOIN new_users AS u ON u.market_code = o.market_code AND u.month_start = o.month_start
LEFT JOIN new_shops AS s ON s.market_code = o.market_code AND s.month_start = o.month_start
ORDER BY o.market_code, o.month_start
