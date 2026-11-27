-- Customers are grouped by the month of their first completed order. Each row
-- says how many of a group ordered again a given number of months later.
WITH activity AS (
    SELECT DISTINCT
        customer_id,
        CAST(DATE_TRUNC('month', order_date) AS DATE) AS order_month
    FROM {{ ref('fct_orders') }}
    WHERE is_completed
),

revenue AS (
    SELECT
        customer_id,
        CAST(DATE_TRUNC('month', order_date) AS DATE) AS order_month,
        SUM(net_revenue) AS net_revenue
    FROM {{ ref('fct_orders') }}
    WHERE is_completed
    GROUP BY 1, 2
),

cohorts AS (
    SELECT customer_id, MIN(order_month) AS cohort_month
    FROM activity
    GROUP BY customer_id
),

sizes AS (
    SELECT cohort_month, COUNT(*) AS cohort_size
    FROM cohorts
    GROUP BY cohort_month
)

SELECT
    CONCAT_WS('|', c.cohort_month, CAST(MONTHS_BETWEEN(a.order_month, c.cohort_month) AS INT)) AS cohort_key,
    c.cohort_month,
    CAST(MONTHS_BETWEEN(a.order_month, c.cohort_month) AS INT) AS months_since_first_order,
    s.cohort_size,
    COUNT(*) AS active_customers,
    ROUND(COUNT(*) / s.cohort_size, 4) AS retention_rate,
    SUM(r.net_revenue) AS net_revenue
FROM cohorts AS c
INNER JOIN activity AS a ON a.customer_id = c.customer_id
INNER JOIN revenue AS r ON r.customer_id = a.customer_id AND r.order_month = a.order_month
INNER JOIN sizes AS s ON s.cohort_month = c.cohort_month
GROUP BY c.cohort_month, a.order_month, s.cohort_size
