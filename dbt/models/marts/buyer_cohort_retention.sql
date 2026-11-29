-- Buyers grouped by the month of their first order: how many came back in each month after.
WITH firsts AS (
    SELECT user_id, market_code, CAST(DATE_TRUNC('month', MIN(order_date)) AS DATE) AS cohort_month
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed AND NOT is_cancelled
    GROUP BY user_id, market_code
),

activity AS (
    SELECT
        user_id,
        CAST(DATE_TRUNC('month', order_date) AS DATE) AS activity_month,
        COUNT(*) AS orders,
        SUM(items_amount_usd) AS gmv_usd
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed AND NOT is_cancelled
    GROUP BY user_id, CAST(DATE_TRUNC('month', order_date) AS DATE)
),

cohorts AS (
    SELECT market_code, cohort_month, COUNT(*) AS cohort_buyers
    FROM firsts
    GROUP BY market_code, cohort_month
)

SELECT
    f.market_code,
    f.cohort_month,
    CAST(MONTHS_BETWEEN(a.activity_month, f.cohort_month) AS INT) AS months_since_first_order,
    c.cohort_buyers,
    COUNT(DISTINCT a.user_id) AS buyers,
    ROUND(COUNT(DISTINCT a.user_id) / c.cohort_buyers, 4) AS retention_rate,
    SUM(a.orders) AS orders,
    ROUND(SUM(a.gmv_usd), 2) AS gmv_usd
FROM firsts AS f
INNER JOIN activity AS a ON a.user_id = f.user_id
INNER JOIN cohorts AS c ON c.market_code = f.market_code AND c.cohort_month = f.cohort_month
GROUP BY f.market_code, f.cohort_month, CAST(MONTHS_BETWEEN(a.activity_month, f.cohort_month) AS INT), c.cohort_buyers
ORDER BY 1, 2, 3
