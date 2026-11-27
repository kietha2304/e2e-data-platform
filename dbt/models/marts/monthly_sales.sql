-- Completed orders by month, customer country, channel and customer segment.
SELECT
    CONCAT_WS('|', CAST(DATE_TRUNC('month', o.order_date) AS DATE), c.country_code, o.channel, c.segment) AS monthly_sales_key,
    CAST(DATE_TRUNC('month', o.order_date) AS DATE) AS order_month,
    c.country_code,
    c.country_name,
    c.region,
    o.channel,
    c.segment,
    COUNT(*) AS orders,
    COUNT(DISTINCT o.customer_id) AS buying_customers,
    SUM(o.total_quantity) AS units_sold,
    SUM(o.net_revenue) AS net_revenue,
    ROUND(SUM(o.net_revenue) / COUNT(*), 2) AS average_order_value
FROM {{ ref('fct_orders') }} AS o
INNER JOIN {{ ref('dim_customers') }} AS c ON c.customer_id = o.customer_id
WHERE o.is_completed
GROUP BY 1, 2, 3, 4, 5, 6, 7
