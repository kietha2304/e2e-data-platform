-- payments, returns, return_items and refunds.

-- A prepaid checkout is paid once, for all its orders. One in twelve needed
-- more than one try. A checkout that was never paid leaves failed attempts,
-- and an expired request once its time ran out. With cash on delivery there
-- is one payment per delivered order, taken by the courier.
CREATE UNLOGGED TABLE seed.payments AS
SELECT ROW_NUMBER() OVER (ORDER BY a.created_at, a.checkout_id, a.status) AS payment_id, a.*
FROM (
  SELECT c.checkout_id, NULL::BIGINT AS order_id, c.payment_method_id, t.total_amount AS amount, 'succeeded' AS status, NULL AS failure_reason,
         c.paid_raw AS created_at, c.paid_raw AS updated_at
  FROM seed.checkouts AS c JOIN seed.checkout_totals AS t USING (checkout_id) CROSS JOIN seed.params AS p
  WHERE NOT c.is_cod AND NOT c.never_paid AND c.paid_raw <= p.seeded_at
  UNION ALL
  -- Failed tries before the one that worked, or before the buyer gave up.
  SELECT c.checkout_id, NULL, c.payment_method_id, t.total_amount, 'failed',
         (ARRAY['insufficient_funds', 'bank_declined', 'authentication_failed', 'timeout', 'insufficient_funds'])[1 + FLOOR(c.u_fail * 61)::INT % 5],
         x.tried_at, x.tried_at + INTERVAL '4 seconds'
  FROM seed.checkouts AS c JOIN seed.checkout_totals AS t USING (checkout_id) CROSS JOIN seed.params AS p
  CROSS JOIN LATERAL GENERATE_SERIES(1, CASE WHEN c.u_fail < 0.02 THEN 2 ELSE 1 END) AS g
  CROSS JOIN LATERAL (SELECT c.ordered_at + (LEAST(c.paid_raw, p.seeded_at) - c.ordered_at) * (g - 0.5) / 3 AS tried_at) AS x
  WHERE NOT c.is_cod AND c.u_fail < CASE WHEN c.never_paid THEN 0.45 ELSE 0.085 END
  UNION ALL
  -- The payment request of a checkout that was not paid: pending while there is time, then expired.
  SELECT c.checkout_id, NULL, c.payment_method_id, t.total_amount, CASE WHEN c.expires_raw <= p.seeded_at AND c.never_paid THEN 'expired' ELSE 'pending' END, NULL,
         c.ordered_at + (LEAST(c.paid_raw, p.seeded_at) - c.ordered_at) * 0.8,
         CASE WHEN c.expires_raw <= p.seeded_at AND c.never_paid THEN c.expires_raw ELSE c.ordered_at + (LEAST(c.paid_raw, p.seeded_at) - c.ordered_at) * 0.8 END
  FROM seed.checkouts AS c JOIN seed.checkout_totals AS t USING (checkout_id) CROSS JOIN seed.params AS p
  WHERE NOT c.is_cod AND (c.never_paid OR c.paid_raw > p.seeded_at)
  UNION ALL
  SELECT o.checkout_id, o.order_id, o.payment_method_id, y.total_amount, 'succeeded', NULL, o.delivered_at, o.delivered_at
  FROM seed.orders AS o JOIN seed.order_money AS y USING (order_id)
  WHERE o.is_cod AND o.delivered_at IS NOT NULL
) AS a;
ANALYZE seed.payments;

INSERT INTO payments (payment_id, checkout_id, order_id, payment_method_id, currency_code, amount, status, failure_reason, provider_reference, created_at, updated_at)
SELECT p.payment_id, p.checkout_id, p.order_id, p.payment_method_id, m.currency_code, p.amount, p.status, p.failure_reason,
       CASE WHEN p.status = 'succeeded' THEN CASE WHEN p.order_id IS NULL THEN 'PAY-' ELSE 'COD-' END || UPPER(SUBSTR(MD5(p.payment_id::TEXT), 1, 14)) END,
       p.created_at, p.updated_at
FROM seed.payments AS p
JOIN seed.checkouts AS c USING (checkout_id)
JOIN seed.markets AS m USING (market_code)
ORDER BY p.payment_id;

INSERT INTO returns (return_id, order_id, user_id, return_type, reason, status, is_disputed, refund_amount, requested_at, resolved_at, updated_at)
SELECT r.return_id, r.order_id, r.user_id, r.return_type, r.reason, r.status, r.is_disputed, COALESCE(y.buyer_refund, 0), r.requested_at, r.resolved_at, r.updated_at
FROM seed.returns AS r LEFT JOIN seed.return_money AS y USING (return_id)
ORDER BY r.return_id;

INSERT INTO return_items (return_item_id, return_id, order_item_id, quantity, created_at)
SELECT return_item_id, return_id, order_item_id, quantity, requested_at FROM seed.return_items ORDER BY return_item_id;

-- Money goes back for a paid order that was cancelled, in full, and for a
-- return that was accepted. The provider confirms within two days.
INSERT INTO refunds (refund_id, order_id, payment_id, return_id, amount, reason, status, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY r.created_at, r.order_id), r.order_id, pay.payment_id, r.return_id, r.amount, r.reason,
       CASE WHEN r.done_at <= p.seeded_at THEN 'completed' ELSE 'pending' END, r.created_at, LEAST(r.done_at, p.seeded_at)
FROM (
  SELECT o.order_id, o.checkout_id, o.is_cod, NULL::BIGINT AS return_id, y.total_amount AS amount, 'cancellation' AS reason, o.cancelled_at AS created_at,
         o.cancelled_at + INTERVAL '1 hour' * (1 + 47 * seed.h(o.order_id, 61)) AS done_at
  FROM seed.orders AS o JOIN seed.order_money AS y USING (order_id)
  WHERE o.status = 'cancelled' AND o.paid_at IS NOT NULL AND o.cancel_reason <> 'returned'
  UNION ALL
  SELECT o.order_id, o.checkout_id, o.is_cod, r.return_id, y.buyer_refund, 'return', r.resolved_at, r.resolved_at + INTERVAL '1 hour' * (1 + 47 * seed.h(o.order_id, 61))
  FROM seed.returns AS r JOIN seed.return_money AS y USING (return_id) JOIN seed.orders AS o ON o.order_id = r.order_id
) AS r
JOIN seed.payments AS pay ON pay.status = 'succeeded' AND pay.checkout_id = r.checkout_id AND pay.order_id IS NOT DISTINCT FROM CASE WHEN r.is_cod THEN r.order_id END
CROSS JOIN seed.params AS p;
