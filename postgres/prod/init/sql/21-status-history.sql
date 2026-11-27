-- order_status_history: one row for each step an order has reached.

INSERT INTO order_status_history (status_change_id, order_id, status, changed_at)
SELECT ROW_NUMBER() OVER (ORDER BY v.changed_at, o.order_id), o.order_id, v.status, v.changed_at
FROM seed.orders AS o
CROSS JOIN LATERAL (VALUES ('pending', o.ordered_at), ('paid', o.paid_at), ('shipped', o.shipped_at),
                           ('delivered', o.delivered_at), ('cancelled', o.cancelled_at)) AS v(status, changed_at)
WHERE v.changed_at IS NOT NULL;
