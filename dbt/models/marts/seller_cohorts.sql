-- Shops grouped by the month they joined: how many are still selling, and how much, in each month after.
WITH activity AS (
    SELECT
        shop_id,
        CAST(DATE_TRUNC('month', order_date) AS DATE) AS activity_month,
        COUNT(*) AS orders,
        SUM(items_amount_usd) AS gmv_usd
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed AND NOT is_cancelled
    GROUP BY shop_id, CAST(DATE_TRUNC('month', order_date) AS DATE)
),

cohorts AS (
    SELECT market_code, joined_month, COUNT(*) AS cohort_shops
    FROM {{ ref('dim_shops') }}
    GROUP BY market_code, joined_month
)

SELECT
    s.market_code,
    s.joined_month AS cohort_month,
    CAST(MONTHS_BETWEEN(a.activity_month, s.joined_month) AS INT) AS months_since_joining,
    c.cohort_shops,
    COUNT(DISTINCT a.shop_id) AS selling_shops,
    ROUND(COUNT(DISTINCT a.shop_id) / c.cohort_shops, 4) AS selling_share,
    SUM(a.orders) AS orders,
    ROUND(SUM(a.gmv_usd), 2) AS gmv_usd
FROM {{ ref('dim_shops') }} AS s
INNER JOIN activity AS a ON a.shop_id = s.shop_id AND a.activity_month >= s.joined_month
INNER JOIN cohorts AS c ON c.market_code = s.market_code AND c.joined_month = s.joined_month
GROUP BY s.market_code, s.joined_month, CAST(MONTHS_BETWEEN(a.activity_month, s.joined_month) AS INT), c.cohort_shops
ORDER BY 1, 2, 3
