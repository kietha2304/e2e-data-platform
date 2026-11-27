SELECT
    order_date,
    COUNT(*) AS orders,
    COUNT_IF(is_completed) AS completed_orders,
    COUNT_IF(is_cancelled) AS cancelled_orders,
    COUNT(DISTINCT CASE WHEN is_completed THEN customer_id END) AS buying_customers,
    COUNT_IF(is_completed AND is_first_order) AS new_customers,
    SUM(CASE WHEN is_completed THEN total_quantity ELSE 0 END) AS units_sold,
    SUM(CASE WHEN is_completed THEN subtotal_amount ELSE 0 END) AS gross_revenue,
    SUM(CASE WHEN is_completed THEN discount_amount ELSE 0 END) AS discounts,
    SUM(CASE WHEN is_completed THEN net_revenue ELSE 0 END) AS net_revenue,
    SUM(CASE WHEN is_completed THEN shipping_amount ELSE 0 END) AS shipping_revenue,
    SUM(CASE WHEN is_completed THEN tax_amount ELSE 0 END) AS tax_collected,
    SUM(refunded_amount) AS refunded_amount,
    ROUND(
        SUM(CASE WHEN is_completed THEN net_revenue ELSE 0 END) / NULLIF(COUNT_IF(is_completed), 0),
        2
    ) AS average_order_value
FROM {{ ref('fct_orders') }}
GROUP BY order_date
