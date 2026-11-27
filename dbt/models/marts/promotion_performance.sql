WITH usage AS (
    SELECT
        promotion_id,
        COUNT(*) AS orders,
        COUNT(DISTINCT customer_id) AS customers,
        COUNT_IF(is_first_order) AS new_customers,
        SUM(subtotal_amount) AS gross_revenue,
        SUM(discount_amount) AS discount_given,
        SUM(net_revenue) AS net_revenue
    FROM {{ ref('fct_orders') }}
    WHERE is_completed AND promotion_id IS NOT NULL
    GROUP BY promotion_id
)

SELECT
    p.promotion_id,
    p.promotion_code,
    p.discount_type,
    p.discount_value,
    p.starts_on,
    p.ends_on,
    p.duration_days,
    COALESCE(u.orders, 0) AS orders,
    COALESCE(u.customers, 0) AS customers,
    COALESCE(u.new_customers, 0) AS new_customers,
    COALESCE(u.gross_revenue, 0) AS gross_revenue,
    COALESCE(u.discount_given, 0) AS discount_given,
    COALESCE(u.net_revenue, 0) AS net_revenue,
    ROUND(u.net_revenue / NULLIF(u.orders, 0), 2) AS average_order_value,
    ROUND(u.discount_given / NULLIF(u.gross_revenue, 0), 4) AS discount_rate
FROM {{ ref('dim_promotions') }} AS p
LEFT JOIN usage AS u ON u.promotion_id = p.promotion_id
