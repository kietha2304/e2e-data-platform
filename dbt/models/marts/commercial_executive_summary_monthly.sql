{{ config(tags=['daily']) }}

-- The whole marketplace per month, in US dollars: sales, the people and shops behind
-- them, what the platform earned, and the change on the month before.
WITH orders AS (
    SELECT
        CAST(DATE_TRUNC('month', order_date) AS DATE) AS month_start,
        COUNT(*) AS orders,
        COUNT(DISTINCT user_id) AS buyers,
        COUNT(DISTINCT shop_id) AS selling_shops,
        SUM(items_amount_usd) AS gmv_usd
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed AND NOT is_cancelled
    GROUP BY CAST(DATE_TRUNC('month', order_date) AS DATE)
),

fees AS (
    SELECT
        CAST(DATE_TRUNC('month', release_date) AS DATE) AS month_start,
        SUM(commission_fee_usd) AS commission_usd,
        SUM(service_fee_usd) AS service_fee_usd,
        SUM(transaction_fee_usd) AS transaction_fee_usd,
        SUM(items_amount_usd) AS settled_gmv_usd
    FROM {{ ref('fct_settlements') }}
    GROUP BY CAST(DATE_TRUNC('month', release_date) AS DATE)
),

ads AS (
    SELECT CAST(DATE_TRUNC('month', stat_date) AS DATE) AS month_start, SUM(spend_usd) AS ad_revenue_usd
    FROM {{ ref('fct_ad_daily') }}
    GROUP BY CAST(DATE_TRUNC('month', stat_date) AS DATE)
),

months AS (
    SELECT month_start FROM orders
    UNION
    SELECT month_start FROM fees
    UNION
    SELECT month_start FROM ads
),

combined AS (
    SELECT
        m.month_start,
        COALESCE(o.orders, 0) AS orders,
        COALESCE(o.buyers, 0) AS buyers,
        COALESCE(o.selling_shops, 0) AS selling_shops,
        COALESCE(o.gmv_usd, 0) AS gmv_usd,
        COALESCE(f.commission_usd, 0) AS commission_usd,
        COALESCE(f.service_fee_usd, 0) AS service_fee_usd,
        COALESCE(f.transaction_fee_usd, 0) AS transaction_fee_usd,
        COALESCE(a.ad_revenue_usd, 0) AS ad_revenue_usd,
        f.settled_gmv_usd
    FROM months AS m
    LEFT JOIN orders AS o ON o.month_start = m.month_start
    LEFT JOIN fees AS f ON f.month_start = m.month_start
    LEFT JOIN ads AS a ON a.month_start = m.month_start
)

SELECT
    month_start,
    orders,
    buyers,
    selling_shops,
    ROUND(gmv_usd, 2) AS gmv_usd,
    ROUND(gmv_usd / NULLIF(orders, 0), 2) AS average_order_value_usd,
    ROUND(commission_usd, 2) AS commission_usd,
    ROUND(service_fee_usd, 2) AS service_fee_usd,
    ROUND(transaction_fee_usd, 2) AS transaction_fee_usd,
    ROUND(ad_revenue_usd, 2) AS ad_revenue_usd,
    ROUND(commission_usd + service_fee_usd + transaction_fee_usd + ad_revenue_usd, 2) AS revenue_usd,
    -- Fees on settled sales, plus advertising on all sales: the same measure as in commercial_market_summary_monthly.
    ROUND(
        (commission_usd + service_fee_usd + transaction_fee_usd) / NULLIF(settled_gmv_usd, 0) + ad_revenue_usd / NULLIF(gmv_usd, 0),
        4
    ) AS take_rate,
    ROUND(gmv_usd / NULLIF(LAG(gmv_usd) OVER (ORDER BY month_start), 0) - 1, 4) AS gmv_growth,
    ROUND(orders / NULLIF(LAG(orders) OVER (ORDER BY month_start), 0) - 1, 4) AS orders_growth,
    ROUND(buyers / NULLIF(LAG(buyers) OVER (ORDER BY month_start), 0) - 1, 4) AS buyers_growth,
    ROUND(
        (commission_usd + service_fee_usd + transaction_fee_usd + ad_revenue_usd)
        / NULLIF(LAG(commission_usd + service_fee_usd + transaction_fee_usd + ad_revenue_usd) OVER (ORDER BY month_start), 0) - 1,
        4
    ) AS revenue_growth
FROM combined
ORDER BY month_start
