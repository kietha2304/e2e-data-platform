-- payments, returns, return_items and refunds.

-- Every paid order has a captured payment. One in twenty needed a second
-- attempt after a declined one, and some orders cancelled before payment were
-- cancelled because the payment was declined.
CREATE UNLOGGED TABLE seed.payments AS
SELECT ROW_NUMBER() OVER (ORDER BY created_at, order_id, is_success) AS payment_id, *
FROM (
  SELECT o.order_id, TRUE AS is_success, m.total AS amount, o.paid_at, o.paid_at AS created_at, o.u_method
  FROM seed.orders AS o JOIN seed.order_money AS m USING (order_id)
  WHERE o.paid_at IS NOT NULL
  UNION ALL
  SELECT o.order_id, FALSE, m.total, NULL, o.paid_at - INTERVAL '1 minute' * (0.5 + 3 * o.u_split), o.u_method
  FROM seed.orders AS o JOIN seed.order_money AS m USING (order_id)
  WHERE o.paid_at IS NOT NULL AND o.u_fail < 0.05
  UNION ALL
  SELECT o.order_id, FALSE, m.total, NULL, o.ordered_at + INTERVAL '1 minute' * (1 + 8 * o.u_split), o.u_method
  FROM seed.orders AS o JOIN seed.order_money AS m USING (order_id)
  WHERE o.paid_at IS NULL AND o.status = 'cancelled' AND o.u_fail < 0.30
) AS attempts;

CREATE UNLOGGED TABLE seed.refunds AS
SELECT ROW_NUMBER() OVER (ORDER BY r.created_at, r.order_id) AS refund_id, pay.payment_id, r.*,
       -- The provider confirms within two days; one refund in 200 fails.
       CASE WHEN r.refunded_raw > p.seeded_at THEN 'pending' WHEN r.u_failed < 0.005 THEN 'failed' ELSE 'completed' END AS status,
       CASE WHEN r.refunded_raw <= p.seeded_at AND r.u_failed >= 0.005 THEN r.refunded_raw END AS refunded_at
FROM (
  -- An order cancelled after payment is refunded in full.
  SELECT o.order_id, NULL::BIGINT AS return_id, m.total AS amount, 'cancellation' AS reason,
         o.cancelled_at AS created_at, o.cancelled_at + INTERVAL '1 hour' * (1 + 47 * o.u_split) AS refunded_raw, o.u_fail AS u_failed
  FROM seed.orders AS o JOIN seed.order_money AS m USING (order_id)
  WHERE o.status = 'cancelled' AND o.paid_at IS NOT NULL
  UNION ALL
  -- A return is refunded once the goods are back and checked.
  SELECT r.order_id, r.return_id, LEAST(i.amount, m.total), 'return', r.refunded_at - INTERVAL '1 hour' * 6, r.refunded_at, 1
  FROM seed.returns AS r
  JOIN (SELECT return_id, SUM(refund_amount) AS amount FROM seed.return_items GROUP BY return_id) AS i USING (return_id)
  JOIN seed.order_money AS m USING (order_id)
  WHERE r.refunded_at IS NOT NULL AND i.amount > 0
  UNION ALL
  -- Now and then support pays a little back for a damaged parcel or as a gesture.
  SELECT o.order_id, NULL, ROUND(LEAST(m.total, 5 + 15 * o.u_split)::NUMERIC, 2),
         CASE WHEN o.u_split < 0.4 THEN 'damaged' ELSE 'goodwill' END,
         o.delivered_at + INTERVAL '1 day' * (1 + 6 * o.u_fail), o.delivered_at + INTERVAL '1 day' * (1.2 + 7 * o.u_fail), 1
  FROM seed.orders AS o JOIN seed.order_money AS m USING (order_id)
  WHERE o.delivered_at IS NOT NULL AND o.u_goodwill < 0.004 AND o.u_return >= 0.085
    AND o.delivered_at + INTERVAL '1 day' * (1 + 6 * o.u_fail) <= (SELECT seeded_at FROM seed.params)
) AS r
JOIN seed.payments AS pay ON pay.order_id = r.order_id AND pay.is_success
CROSS JOIN seed.params AS p;

INSERT INTO payments (payment_id, order_id, method, amount, status, paid_at, created_at, updated_at)
SELECT p.payment_id, p.order_id,
       CASE WHEN p.u_method < 0.58 THEN 'card' WHEN p.u_method < 0.80 THEN 'wallet'
            WHEN p.u_method < 0.92 THEN 'bank_transfer' ELSE 'cash_on_delivery' END,
       p.amount,
       CASE WHEN NOT p.is_success THEN 'failed'
            WHEN r.refunded >= p.amount THEN 'refunded'
            WHEN r.refunded > 0 THEN 'partially_refunded'
            ELSE 'captured' END,
       p.paid_at, p.created_at, GREATEST(p.created_at, r.last_refunded_at)
FROM seed.payments AS p
LEFT JOIN (
  SELECT payment_id, SUM(amount) AS refunded, MAX(refunded_at) AS last_refunded_at
  FROM seed.refunds WHERE status = 'completed' GROUP BY payment_id
) AS r ON r.payment_id = p.payment_id AND p.is_success
ORDER BY p.payment_id;

INSERT INTO returns (return_id, order_id, status, reason, requested_at, received_at, created_at, updated_at)
SELECT return_id, order_id, status, reason, requested_at, received_at, requested_at, updated_at
FROM seed.returns
ORDER BY return_id;

INSERT INTO return_items (return_item_id, return_id, order_item_id, quantity, condition, created_at, updated_at)
SELECT return_item_id, return_id, order_item_id, quantity, condition, requested_at, requested_at
FROM seed.return_items
ORDER BY return_item_id;

INSERT INTO refunds (refund_id, payment_id, order_id, return_id, amount, reason, status, refunded_at, created_at, updated_at)
SELECT refund_id, payment_id, order_id, return_id, amount, reason, status, refunded_at, created_at, COALESCE(refunded_at, created_at)
FROM seed.refunds
ORDER BY refund_id;
