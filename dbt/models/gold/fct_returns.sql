-- One row per order line sent back.
SELECT
    ri.return_item_id,
    ri.return_id,
    r.order_id,
    ri.order_item_id,
    i.product_id,
    o.customer_id,
    r.return_status,
    r.return_reason,
    ri.condition,
    ri.quantity,
    ROUND(ri.quantity * i.net_amount / i.quantity, 2) AS returned_amount,
    r.requested_at,
    CAST(r.requested_at AS DATE) AS request_date,
    r.received_at,
    ROUND((UNIX_TIMESTAMP(r.received_at) - UNIX_TIMESTAMP(r.requested_at)) / 86400, 2) AS days_to_receive
FROM {{ ref('stg_shop__return_items') }} AS ri
INNER JOIN {{ ref('stg_shop__returns') }} AS r ON r.return_id = ri.return_id
INNER JOIN {{ ref('stg_shop__order_items') }} AS i ON i.order_item_id = ri.order_item_id
INNER JOIN {{ ref('stg_shop__orders') }} AS o ON o.order_id = r.order_id
