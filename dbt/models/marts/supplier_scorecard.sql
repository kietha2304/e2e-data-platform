WITH deliveries AS (
    SELECT
        supplier_id,
        COUNT(DISTINCT purchase_order_id) AS purchase_orders,
        COUNT(DISTINCT CASE WHEN NOT is_received THEN purchase_order_id END) AS open_purchase_orders,
        COUNT(DISTINCT CASE WHEN is_received THEN purchase_order_id END) AS received_purchase_orders,
        COUNT(DISTINCT CASE WHEN is_late THEN purchase_order_id END) AS late_purchase_orders,
        ROUND(AVG(lead_time_days), 1) AS average_lead_time_days,
        SUM(CASE WHEN is_received THEN quantity_ordered ELSE 0 END) AS units_ordered,
        SUM(quantity_received) AS units_received,
        SUM(received_amount) AS spend
    FROM {{ ref('fct_purchase_order_items') }}
    GROUP BY supplier_id
)

SELECT
    s.supplier_id,
    s.supplier_name,
    s.country_name,
    s.lead_time_days AS quoted_lead_time_days,
    COALESCE(d.purchase_orders, 0) AS purchase_orders,
    COALESCE(d.open_purchase_orders, 0) AS open_purchase_orders,
    d.average_lead_time_days,
    COALESCE(d.late_purchase_orders, 0) AS late_purchase_orders,
    ROUND(d.late_purchase_orders / NULLIF(d.received_purchase_orders, 0), 4) AS late_delivery_rate,
    ROUND(d.units_received / NULLIF(d.units_ordered, 0), 4) AS fill_rate,
    COALESCE(d.spend, 0) AS spend
FROM {{ ref('dim_suppliers') }} AS s
LEFT JOIN deliveries AS d ON d.supplier_id = s.supplier_id
