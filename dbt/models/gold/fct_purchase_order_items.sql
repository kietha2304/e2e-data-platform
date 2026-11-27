SELECT
    i.purchase_order_item_id,
    i.purchase_order_id,
    po.supplier_id,
    po.warehouse_id,
    i.product_id,
    po.purchase_order_status,
    i.quantity_ordered,
    i.quantity_received,
    -- Share of the ordered units that arrived. Unknown until the delivery is in.
    CASE WHEN po.received_at IS NOT NULL THEN ROUND(i.quantity_received / i.quantity_ordered, 4) END AS fill_rate,
    i.unit_cost,
    i.quantity_ordered * i.unit_cost AS ordered_amount,
    i.quantity_received * i.unit_cost AS received_amount,
    po.ordered_at,
    CAST(po.ordered_at AS DATE) AS order_date,
    po.expected_at,
    po.received_at,
    po.received_at IS NOT NULL AS is_received,
    ROUND((UNIX_TIMESTAMP(po.received_at) - UNIX_TIMESTAMP(po.ordered_at)) / 86400, 1) AS lead_time_days,
    ROUND((UNIX_TIMESTAMP(po.received_at) - UNIX_TIMESTAMP(po.expected_at)) / 86400, 1) AS days_late,
    po.received_at > po.expected_at AS is_late
FROM {{ ref('stg_shop__purchase_order_items') }} AS i
INNER JOIN {{ ref('stg_shop__purchase_orders') }} AS po ON po.purchase_order_id = i.purchase_order_id
