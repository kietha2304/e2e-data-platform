-- One row per day with the figures management looks at first. Each comes from
-- the mart that owns it, so the numbers agree everywhere.
WITH deliveries AS (
    SELECT
        CAST(delivered_at AS DATE) AS date_day,
        COUNT(*) AS parcels_delivered,
        ROUND(COUNT_IF(is_on_time) / COUNT(*), 4) AS on_time_delivery_rate
    FROM {{ ref('fct_shipments') }}
    WHERE is_delivered
    GROUP BY 1
),

returns AS (
    SELECT request_date AS date_day, COUNT(DISTINCT return_id) AS returns_requested
    FROM {{ ref('fct_returns') }}
    GROUP BY request_date
),

tickets AS (
    SELECT
        open_date AS date_day,
        COUNT(*) AS tickets_opened,
        ROUND(AVG(satisfaction_score), 2) AS average_satisfaction
    FROM {{ ref('fct_support_tickets') }}
    GROUP BY open_date
)

SELECT
    m.date_day,
    COALESCE(s.orders, 0) AS orders,
    COALESCE(s.completed_orders, 0) AS completed_orders,
    m.net_revenue,
    s.average_order_value,
    m.gross_margin,
    m.gross_margin_rate,
    m.refunded_amount,
    COALESCE(s.buying_customers, 0) AS buying_customers,
    COALESCE(s.new_customers, 0) AS new_customers,
    c.cart_conversion_rate,
    COALESCE(d.parcels_delivered, 0) AS parcels_delivered,
    d.on_time_delivery_rate,
    COALESCE(r.returns_requested, 0) AS returns_requested,
    COALESCE(t.tickets_opened, 0) AS tickets_opened,
    t.average_satisfaction
FROM {{ ref('revenue_and_margin_daily') }} AS m
LEFT JOIN {{ ref('daily_sales') }} AS s ON s.order_date = m.date_day
LEFT JOIN {{ ref('cart_conversion_daily') }} AS c ON c.cart_date = m.date_day
LEFT JOIN deliveries AS d ON d.date_day = m.date_day
LEFT JOIN returns AS r ON r.date_day = m.date_day
LEFT JOIN tickets AS t ON t.date_day = m.date_day
