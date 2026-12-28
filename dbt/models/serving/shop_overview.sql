-- One row per shop: the header of its dashboard. "Today" is the newest order
-- date in the shop's market, so the figures stay meaningful when the pipeline
-- is a few hours behind.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date, MIN(order_date) AS data_start_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

sales AS (
    SELECT
        o.shop_id,
        SUM(CASE WHEN o.order_date = t.as_of_date AND NOT o.is_cancelled THEN o.items_amount ELSE 0 END) AS sales_today,
        COUNT_IF(o.order_date = t.as_of_date AND NOT o.is_cancelled) AS orders_today,
        SUM(CASE WHEN o.order_date = DATE_SUB(t.as_of_date, 1) AND NOT o.is_cancelled THEN o.items_amount ELSE 0 END) AS sales_yesterday,
        COUNT_IF(o.order_date = DATE_SUB(t.as_of_date, 1) AND NOT o.is_cancelled) AS orders_yesterday,
        SUM(CASE WHEN o.order_date > DATE_SUB(t.as_of_date, 7) AND NOT o.is_cancelled THEN o.items_amount ELSE 0 END) AS sales_7d,
        COUNT_IF(o.order_date > DATE_SUB(t.as_of_date, 7) AND NOT o.is_cancelled) AS orders_7d,
        SUM(CASE WHEN o.order_date > DATE_SUB(t.as_of_date, 14) AND o.order_date <= DATE_SUB(t.as_of_date, 7) AND NOT o.is_cancelled THEN o.items_amount ELSE 0 END) AS sales_prev_7d,
        COUNT_IF(o.order_date > DATE_SUB(t.as_of_date, 14) AND o.order_date <= DATE_SUB(t.as_of_date, 7) AND NOT o.is_cancelled) AS orders_prev_7d,
        SUM(CASE WHEN o.order_date > DATE_SUB(t.as_of_date, 30) AND NOT o.is_cancelled THEN o.items_amount ELSE 0 END) AS sales_30d,
        COUNT_IF(o.order_date > DATE_SUB(t.as_of_date, 30) AND NOT o.is_cancelled) AS orders_30d,
        SUM(CASE WHEN o.order_date <= DATE_SUB(t.as_of_date, 30) AND NOT o.is_cancelled THEN o.items_amount ELSE 0 END) AS sales_prev_30d,
        COUNT_IF(o.order_date <= DATE_SUB(t.as_of_date, 30) AND NOT o.is_cancelled) AS orders_prev_30d
    FROM {{ ref('fct_orders') }} AS o
    INNER JOIN today AS t ON t.market_code = o.market_code
    WHERE o.is_confirmed AND o.order_date > DATE_SUB(t.as_of_date, 60)
    GROUP BY o.shop_id
),

-- Sold and not yet released to the wallet, however old the order. Before fees and shipping.
escrow AS (
    SELECT shop_id, SUM(items_amount - shop_voucher_amount) AS escrow_pending_amount
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed AND NOT is_cancelled AND NOT is_completed
    GROUP BY shop_id
),

visitors AS (
    SELECT f.shop_id, SUM(f.unique_visitors) AS visitors_30d
    FROM {{ ref('fct_product_traffic_daily') }} AS f
    INNER JOIN today AS t ON t.market_code = f.market_code
    WHERE f.traffic_date > DATE_SUB(t.as_of_date, 30)
    GROUP BY f.shop_id
),

penalties AS (
    SELECT p.shop_id, SUM(p.points) AS penalty_points_quarter
    FROM {{ ref('fct_penalty_points') }} AS p
    INNER JOIN today AS t ON t.market_code = p.market_code
    WHERE p.quarter = CONCAT(YEAR(t.as_of_date), '-Q', QUARTER(t.as_of_date))
    GROUP BY p.shop_id
)

SELECT
    s.shop_id,
    s.shop_name,
    s.market_code,
    s.currency_code,
    s.shop_type,
    s.shop_status AS status,
    s.joined_date,
    CAST(s.rating_average AS DECIMAL(3, 2)) AS rating_average,
    CAST(s.rating_count AS INT) AS rating_count,
    CAST(s.follower_count AS INT) AS follower_count,
    CAST(s.active_products AS INT) AS active_products,
    CAST(s.wallet_balance AS DECIMAL(16, 2)) AS wallet_balance,
    CAST(COALESCE(e.escrow_pending_amount, 0) AS DECIMAL(16, 2)) AS escrow_pending_amount,
    CAST(s.ad_credit_balance AS DECIMAL(16, 2)) AS ad_credit_balance,
    CAST(COALESCE(p.penalty_points_quarter, 0) AS INT) AS penalty_points_quarter,
    CAST(COALESCE(x.sales_today, 0) AS DECIMAL(16, 2)) AS sales_today,
    CAST(COALESCE(x.orders_today, 0) AS INT) AS orders_today,
    CAST(COALESCE(x.sales_yesterday, 0) AS DECIMAL(16, 2)) AS sales_yesterday,
    CAST(COALESCE(x.orders_yesterday, 0) AS INT) AS orders_yesterday,
    CAST(COALESCE(x.sales_7d, 0) AS DECIMAL(16, 2)) AS sales_7d,
    CAST(COALESCE(x.orders_7d, 0) AS INT) AS orders_7d,
    CAST(COALESCE(x.sales_prev_7d, 0) AS DECIMAL(16, 2)) AS sales_prev_7d,
    CAST(COALESCE(x.orders_prev_7d, 0) AS INT) AS orders_prev_7d,
    CAST(COALESCE(x.sales_30d, 0) AS DECIMAL(16, 2)) AS sales_30d,
    CAST(COALESCE(x.orders_30d, 0) AS INT) AS orders_30d,
    CAST(COALESCE(x.sales_prev_30d, 0) AS DECIMAL(16, 2)) AS sales_prev_30d,
    CAST(COALESCE(x.orders_prev_30d, 0) AS INT) AS orders_prev_30d,
    CAST(COALESCE(v.visitors_30d, 0) AS BIGINT) AS visitors_30d,
    CAST(COALESCE(x.orders_30d, 0) / NULLIF(v.visitors_30d, 0) AS DECIMAL(8, 4)) AS conversion_rate_30d,
    t.as_of_date,
    t.data_start_date,
    CURRENT_TIMESTAMP() AS refreshed_at
FROM {{ ref('dim_shops') }} AS s
INNER JOIN today AS t ON t.market_code = s.market_code
LEFT JOIN sales AS x ON x.shop_id = s.shop_id
LEFT JOIN escrow AS e ON e.shop_id = s.shop_id
LEFT JOIN visitors AS v ON v.shop_id = s.shop_id
LEFT JOIN penalties AS p ON p.shop_id = s.shop_id
ORDER BY s.shop_id
