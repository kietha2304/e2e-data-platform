-- Revenue and cost by order date, refunds by the date the money went back.
WITH sales AS (
    SELECT
        order_date,
        SUM(gross_amount) AS gross_revenue,
        SUM(discount_amount) AS discounts,
        SUM(net_amount) AS net_revenue,
        SUM(cost_amount) AS cost_of_goods,
        SUM(margin_amount) AS gross_margin
    FROM {{ ref('fct_order_items') }}
    WHERE is_completed
    GROUP BY order_date
),

refunds AS (
    SELECT refund_date, SUM(amount) AS refunded_amount
    FROM {{ ref('fct_refunds') }}
    WHERE refund_status = 'completed'
    GROUP BY refund_date
),

days AS (
    SELECT date_day
    FROM {{ ref('dim_dates') }}
    WHERE date_day BETWEEN (SELECT MIN(order_date) FROM sales) AND CURRENT_DATE()
)

SELECT
    d.date_day,
    COALESCE(s.gross_revenue, 0) AS gross_revenue,
    COALESCE(s.discounts, 0) AS discounts,
    COALESCE(s.net_revenue, 0) AS net_revenue,
    COALESCE(s.cost_of_goods, 0) AS cost_of_goods,
    COALESCE(s.gross_margin, 0) AS gross_margin,
    ROUND(s.gross_margin / NULLIF(s.net_revenue, 0), 4) AS gross_margin_rate,
    COALESCE(r.refunded_amount, 0) AS refunded_amount
FROM days AS d
LEFT JOIN sales AS s ON s.order_date = d.date_day
LEFT JOIN refunds AS r ON r.refund_date = d.date_day
