-- order_status_history: one row for each step an order has taken, in the
-- order the steps happened. A prepaid order starts unpaid; a cash-on-delivery
-- order goes straight to the seller.

-- Sorting six million rows by time is this session's main work.
SET work_mem = '128MB';

INSERT INTO order_status_history (status_change_id, order_id, from_status, to_status, changed_at)
SELECT ROW_NUMBER() OVER (ORDER BY x.changed_at, o.order_id, x.step), o.order_id, x.from_status, x.to_status, x.changed_at
FROM seed.orders AS o
CROSS JOIN LATERAL (VALUES (1, NULL, CASE WHEN o.is_cod THEN NULL ELSE 'unpaid' END, o.ordered_at),
                           (2, CASE WHEN o.is_cod THEN NULL ELSE 'unpaid' END, 'to_ship', o.started_at),
                           (3, 'to_ship', 'shipped', o.shipped_at),
                           (4, 'shipped', 'delivered', o.delivered_at),
                           (5, 'delivered', 'completed', o.completed_at),
                           (6, CASE WHEN o.delivered_at IS NOT NULL THEN 'delivered' WHEN o.shipped_at IS NOT NULL THEN 'shipped'
                                    WHEN o.started_at IS NOT NULL THEN 'to_ship' ELSE 'unpaid' END, 'cancelled', o.cancelled_at)
     ) AS x(step, from_status, to_status, changed_at)
WHERE x.changed_at IS NOT NULL AND x.to_status IS NOT NULL;
