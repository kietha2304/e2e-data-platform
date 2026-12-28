{{ config(tags=['daily']) }}

-- What buyers are worth after their first order: per market and month of first order,
-- the average orders and spend within 30, 90 and 180 days of it.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

spend AS (
    SELECT
        b.user_id,
        b.market_code,
        b.first_order_month,
        COUNT_IF(DATEDIFF(o.order_date, b.first_order_date) < 30) AS orders_30d,
        SUM(CASE WHEN DATEDIFF(o.order_date, b.first_order_date) < 30 THEN o.total_amount_usd ELSE 0 END) AS spend_usd_30d,
        COUNT_IF(DATEDIFF(o.order_date, b.first_order_date) < 90) AS orders_90d,
        SUM(CASE WHEN DATEDIFF(o.order_date, b.first_order_date) < 90 THEN o.total_amount_usd ELSE 0 END) AS spend_usd_90d,
        COUNT_IF(DATEDIFF(o.order_date, b.first_order_date) < 180) AS orders_180d,
        SUM(CASE WHEN DATEDIFF(o.order_date, b.first_order_date) < 180 THEN o.total_amount_usd ELSE 0 END) AS spend_usd_180d
    FROM {{ ref('dim_buyers') }} AS b
    INNER JOIN {{ ref('fct_orders') }} AS o ON o.user_id = b.user_id
    WHERE o.is_confirmed AND NOT o.is_cancelled
    GROUP BY b.user_id, b.market_code, b.first_order_month
)

SELECT
    s.market_code,
    s.first_order_month AS cohort_month,
    COUNT(*) AS buyers,
    DATEDIFF(t.as_of_date, LAST_DAY(s.first_order_month)) AS days_since_cohort_closed,
    ROUND(AVG(s.orders_30d), 2) AS average_orders_30d,
    ROUND(AVG(s.spend_usd_30d), 2) AS average_spend_usd_30d,
    ROUND(AVG(s.orders_90d), 2) AS average_orders_90d,
    ROUND(AVG(s.spend_usd_90d), 2) AS average_spend_usd_90d,
    ROUND(AVG(s.orders_180d), 2) AS average_orders_180d,
    ROUND(AVG(s.spend_usd_180d), 2) AS average_spend_usd_180d
FROM spend AS s
INNER JOIN today AS t ON t.market_code = s.market_code
GROUP BY s.market_code, s.first_order_month, t.as_of_date
ORDER BY s.market_code, cohort_month
