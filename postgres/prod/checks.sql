-- Consistency checks for the seeded marketplace database.
--
--   psql -U postgres -d marketplace -f checks.sql
--
-- Prints one row per check: its name and the number of rows that break the
-- rule. 0 means the check passes. The checks read the public tables only, so
-- they can be run again at any time, also after the traffic simulator has
-- been writing; the row-count and share checks at the end describe the seed.
\set ON_ERROR_STOP on
\pset pager off
SET client_min_messages = warning;
SET jit = off;
SET work_mem = '64MB';
SET max_parallel_workers_per_gather = 0;

CREATE TEMP TABLE checks (check_no SERIAL, name TEXT, violations BIGINT);

-- =============================================================== order money
INSERT INTO checks (name, violations) SELECT 'order total = items - vouchers - coins + shipping - shipping discount', COUNT(*) FROM orders
WHERE total_amount <> items_amount - shop_voucher_amount - platform_voucher_amount - coins_redeemed_amount + shipping_fee - shipping_discount_amount
   OR total_amount < 0 OR shipping_discount_amount > shipping_fee OR LEAST(items_amount, shop_voucher_amount, platform_voucher_amount, coins_redeemed_amount, shipping_fee, shipping_discount_amount) < 0;

INSERT INTO checks (name, violations) SELECT 'order items_amount = sum of its lines', COUNT(*)
FROM orders AS o LEFT JOIN (SELECT order_id, SUM(unit_price * quantity) AS amount FROM order_items GROUP BY order_id) AS i USING (order_id)
WHERE i.amount IS DISTINCT FROM o.items_amount;

INSERT INTO checks (name, violations) SELECT 'order line: unit price <= list price, campaign and price source agree', COUNT(*) FROM order_items
WHERE unit_price > original_price OR (price_source = 'campaign') <> (campaign_id IS NOT NULL);

INSERT INTO checks (name, violations) SELECT 'order line sold at a campaign price is enrolled in the campaign at that price', COUNT(*)
FROM order_items AS i LEFT JOIN campaign_products AS c ON c.campaign_id = i.campaign_id AND c.variant_id = i.variant_id AND c.status = 'approved'
WHERE i.campaign_id IS NOT NULL AND c.campaign_price IS DISTINCT FROM i.unit_price;

INSERT INTO checks (name, violations) SELECT 'order line of an order: product of the shop, variant of the product', COUNT(*)
FROM order_items AS i JOIN orders AS o USING (order_id) JOIN products AS p USING (product_id) JOIN product_variants AS v USING (variant_id)
WHERE p.shop_id <> o.shop_id OR v.product_id <> i.product_id;

INSERT INTO checks (name, violations) SELECT 'checkout total and order count = its orders', COUNT(*)
FROM checkouts AS c LEFT JOIN (SELECT checkout_id, SUM(total_amount) AS amount, COUNT(*) AS n, COUNT(DISTINCT shop_id) AS shops FROM orders GROUP BY checkout_id) AS o USING (checkout_id)
WHERE o.amount IS DISTINCT FROM c.total_amount OR o.n IS DISTINCT FROM c.order_count OR o.shops <> o.n;

INSERT INTO checks (name, violations) SELECT 'order agrees with its checkout: buyer, market, time, payment on delivery', COUNT(*)
FROM orders AS o JOIN checkouts AS c USING (checkout_id) JOIN payment_methods AS pm USING (payment_method_id) JOIN shops AS s ON s.shop_id = o.shop_id
WHERE o.user_id <> c.user_id OR o.market_code <> c.market_code OR o.ordered_at <> c.created_at OR o.is_cod <> (pm.method_type = 'cod')
   OR pm.market_code <> c.market_code OR s.market_code <> o.market_code OR o.currency_code <> c.currency_code;

INSERT INTO checks (name, violations) SELECT 'order_vouchers add up to the order''s voucher amounts, per funder and kind', COUNT(*)
FROM orders AS o
LEFT JOIN (
  SELECT ov.order_id, COALESCE(SUM(ov.discount_amount) FILTER (WHERE ov.funded_by = 'shop'), 0) AS by_shop,
         COALESCE(SUM(ov.discount_amount) FILTER (WHERE ov.funded_by = 'platform' AND v.voucher_type <> 'free_shipping'), 0) AS by_platform,
         COALESCE(SUM(ov.discount_amount) FILTER (WHERE v.voucher_type = 'free_shipping'), 0) AS on_shipping,
         COUNT(*) FILTER (WHERE ov.funded_by <> v.issuer_type) AS wrong_funder
  FROM order_vouchers AS ov JOIN vouchers AS v USING (voucher_id) GROUP BY ov.order_id
) AS x USING (order_id)
WHERE COALESCE(x.by_shop, 0) <> o.shop_voucher_amount OR COALESCE(x.by_platform, 0) <> o.platform_voucher_amount
   OR COALESCE(x.on_shipping, 0) <> o.shipping_discount_amount OR COALESCE(x.wrong_funder, 0) > 0;

INSERT INTO checks (name, violations) SELECT 'voucher used within its rules: market, shop, period, minimum spend, discount', COUNT(*)
FROM order_vouchers AS ov JOIN orders AS o USING (order_id) JOIN vouchers AS v USING (voucher_id)
WHERE v.market_code <> o.market_code OR (v.shop_id IS NOT NULL AND v.shop_id <> o.shop_id) OR o.ordered_at < v.starts_at OR o.ordered_at >= v.ends_at
   OR o.items_amount < v.min_spend
   OR ov.discount_amount <> CASE v.voucher_type WHEN 'fixed_amount' THEN v.discount_value WHEN 'percentage' THEN LEAST(v.max_discount_amount, ROUND(o.items_amount * v.discount_value / 100, 2))
                                                ELSE LEAST(o.shipping_fee, v.discount_value) END;

INSERT INTO checks (name, violations) SELECT 'voucher counters = claims and uses; a use has the buyer''s used claim', SUM(n) FROM (
  SELECT COUNT(*) AS n
  FROM vouchers AS v
  LEFT JOIN (SELECT voucher_id, COUNT(*) AS claimed, COUNT(*) FILTER (WHERE status = 'used') AS used FROM voucher_claims GROUP BY voucher_id) AS c USING (voucher_id)
  LEFT JOIN (SELECT voucher_id, COUNT(*) AS used FROM order_vouchers GROUP BY voucher_id) AS u USING (voucher_id)
  WHERE v.claimed_count <> COALESCE(c.claimed, 0) OR v.used_count <> COALESCE(u.used, 0) OR COALESCE(c.used, 0) <> COALESCE(u.used, 0) OR v.total_quantity < v.claimed_count
  UNION ALL
  SELECT COUNT(*) FROM order_vouchers AS ov JOIN orders AS o USING (order_id)
  LEFT JOIN voucher_claims AS c ON c.voucher_id = ov.voucher_id AND c.user_id = o.user_id AND c.status = 'used' AND c.used_at = o.ordered_at AND c.claimed_at <= c.used_at
  WHERE c.voucher_claim_id IS NULL
  UNION ALL
  SELECT COUNT(*) FROM (SELECT 1 FROM voucher_claims GROUP BY voucher_id, user_id HAVING COUNT(*) > 1) AS d
) AS x;

-- ================================================================ life cycle
INSERT INTO checks (name, violations) SELECT 'order status agrees with its timestamps and cancel fields', COUNT(*) FROM orders
WHERE (status = 'cancelled') <> (cancelled_at IS NOT NULL) OR (status = 'completed') <> (completed_at IS NOT NULL)
   OR (status = 'cancelled') <> (cancel_reason IS NOT NULL) OR (status = 'cancelled') <> (cancelled_by IS NOT NULL)
   OR (status = 'delivered' AND delivered_at IS NULL) OR (status = 'shipped' AND (shipped_at IS NULL OR delivered_at IS NOT NULL))
   OR (status = 'to_ship' AND (shipped_at IS NOT NULL OR (NOT is_cod AND paid_at IS NULL)))
   OR (status = 'unpaid' AND (is_cod OR paid_at IS NOT NULL OR shipped_at IS NOT NULL))
   OR (completed_at IS NOT NULL AND delivered_at IS NULL) OR (delivered_at IS NOT NULL AND shipped_at IS NULL)
   OR (shipped_at IS NOT NULL AND NOT is_cod AND paid_at IS NULL) OR (is_cod AND paid_at IS DISTINCT FROM delivered_at)
   OR (ship_by_at IS NULL) <> (NOT is_cod AND paid_at IS NULL)
   OR ordered_at > COALESCE(paid_at, ordered_at) OR (NOT is_cod AND paid_at > shipped_at) OR shipped_at > delivered_at OR delivered_at > completed_at
   OR cancelled_at < GREATEST(ordered_at, CASE WHEN NOT is_cod THEN paid_at END, shipped_at, delivered_at)
   OR updated_at <> GREATEST(ordered_at, paid_at, shipped_at, delivered_at, completed_at, cancelled_at);

INSERT INTO checks (name, violations) SELECT 'status history: a chain from the first status to the order''s status, in time order', COUNT(*)
FROM (
  SELECT h.order_id, h.from_status, h.to_status, h.changed_at,
         LAG(h.to_status) OVER w AS previous_status, LAG(h.changed_at) OVER w AS previous_at, LEAD(h.status_change_id) OVER w AS next_id
  FROM order_status_history AS h WINDOW w AS (PARTITION BY h.order_id ORDER BY h.status_change_id)
) AS h JOIN orders AS o USING (order_id)
WHERE h.from_status IS DISTINCT FROM h.previous_status OR h.changed_at < h.previous_at
   OR (h.previous_status IS NULL AND (h.to_status <> CASE WHEN o.is_cod THEN 'to_ship' ELSE 'unpaid' END OR h.changed_at <> o.ordered_at))
   OR (h.next_id IS NULL AND h.to_status <> o.status)
   OR (h.from_status IS NOT NULL AND (h.from_status, h.to_status) NOT IN (('unpaid', 'to_ship'), ('to_ship', 'shipped'), ('shipped', 'delivered'), ('delivered', 'completed'),
                                           ('unpaid', 'cancelled'), ('to_ship', 'cancelled'), ('shipped', 'cancelled'), ('delivered', 'cancelled')));

INSERT INTO checks (name, violations) SELECT 'status history has exactly the steps the order''s timestamps show', COUNT(*)
FROM orders AS o
LEFT JOIN (
  SELECT order_id, COUNT(*) AS steps, MIN(changed_at) FILTER (WHERE to_status = 'to_ship' AND from_status IS NOT NULL) AS paid_at,
         MIN(changed_at) FILTER (WHERE to_status = 'shipped') AS shipped_at, MIN(changed_at) FILTER (WHERE to_status = 'delivered') AS delivered_at,
         MIN(changed_at) FILTER (WHERE to_status = 'completed') AS completed_at, MIN(changed_at) FILTER (WHERE to_status = 'cancelled') AS cancelled_at
  FROM order_status_history GROUP BY order_id
) AS h USING (order_id)
WHERE h.steps IS DISTINCT FROM 1 + (NOT o.is_cod AND o.paid_at IS NOT NULL)::INT + (o.shipped_at IS NOT NULL)::INT + (o.delivered_at IS NOT NULL)::INT
                               + (o.completed_at IS NOT NULL)::INT + (o.cancelled_at IS NOT NULL)::INT
   OR (NOT o.is_cod AND h.paid_at IS DISTINCT FROM o.paid_at) OR h.shipped_at IS DISTINCT FROM o.shipped_at OR h.delivered_at IS DISTINCT FROM o.delivered_at
   OR h.completed_at IS DISTINCT FROM o.completed_at OR h.cancelled_at IS DISTINCT FROM o.cancelled_at;

INSERT INTO checks (name, violations) SELECT 'unpaid orders are cancelled by the system 1 to 3 days after ordering', COUNT(*) FROM orders
WHERE (cancel_reason = 'payment_timeout' AND (cancelled_by <> 'system' OR is_cod OR paid_at IS NOT NULL OR cancelled_at - ordered_at NOT BETWEEN INTERVAL '1 day' AND INTERVAL '3 days'))
   OR (status = 'unpaid' AND ordered_at < NOW() - INTERVAL '3 days 1 hour')
   OR (cancel_reason = 'out_of_stock' AND cancelled_by <> 'seller') OR (cancel_reason = 'delivery_failed' AND shipped_at IS NULL);

-- ================================================================== payments
INSERT INTO checks (name, violations) SELECT 'prepaid checkout: one succeeded payment for its total when paid, none when not', COUNT(*)
FROM checkouts AS c JOIN payment_methods AS pm USING (payment_method_id)
JOIN (SELECT checkout_id, BOOL_OR(paid_at IS NOT NULL) AS paid, BOOL_AND(paid_at IS NOT NULL) AS all_paid, MIN(paid_at) AS paid_at, MAX(paid_at) AS last_paid_at,
             BOOL_OR(cancel_reason = 'payment_timeout') AS timed_out
      FROM orders GROUP BY checkout_id) AS o USING (checkout_id)
LEFT JOIN (SELECT checkout_id, COUNT(*) FILTER (WHERE status = 'succeeded') AS succeeded, MIN(amount) FILTER (WHERE status = 'succeeded') AS amount,
                  MIN(created_at) FILTER (WHERE status = 'succeeded') AS paid_at, MAX(created_at) FILTER (WHERE status <> 'succeeded') AS last_other_at,
                  COUNT(*) FILTER (WHERE status = 'pending') AS pending, COUNT(*) FILTER (WHERE order_id IS NOT NULL) AS per_order
           FROM payments GROUP BY checkout_id) AS p USING (checkout_id)
WHERE pm.method_type <> 'cod'
  AND (o.paid <> o.all_paid OR o.paid_at IS DISTINCT FROM o.last_paid_at OR COALESCE(p.succeeded, 0) <> o.paid::INT OR COALESCE(p.per_order, 0) > 0
       OR (o.paid AND (p.amount <> c.total_amount OR p.paid_at <> o.paid_at OR p.last_other_at > p.paid_at))
       OR (o.timed_out AND COALESCE(p.pending, 0) > 0));

INSERT INTO checks (name, violations) SELECT 'cash on delivery: one payment per delivered order, at delivery, none otherwise', COUNT(*)
FROM orders AS o
LEFT JOIN (SELECT order_id, COUNT(*) AS n, MIN(amount) AS amount, MIN(created_at) AS paid_at, BOOL_AND(status = 'succeeded') AS succeeded, MIN(checkout_id) AS checkout_id,
                  MIN(payment_method_id) AS payment_method_id
           FROM payments WHERE order_id IS NOT NULL GROUP BY order_id) AS p USING (order_id)
LEFT JOIN payment_methods AS pm ON pm.payment_method_id = p.payment_method_id
WHERE (NOT o.is_cod AND p.n IS NOT NULL)
   OR (o.is_cod AND (COALESCE(p.n, 0) <> (o.delivered_at IS NOT NULL)::INT
                     OR (p.n = 1 AND (p.amount <> o.total_amount OR p.paid_at <> o.delivered_at OR NOT p.succeeded OR p.checkout_id <> o.checkout_id OR pm.method_type <> 'cod'))));

INSERT INTO checks (name, violations) SELECT 'cash-on-delivery checkout has no payment of its own', COUNT(*)
FROM payments AS p JOIN checkouts AS c USING (checkout_id) JOIN payment_methods AS pm ON pm.payment_method_id = c.payment_method_id
WHERE (pm.method_type = 'cod') <> (p.order_id IS NOT NULL) OR p.payment_method_id <> c.payment_method_id OR p.currency_code <> c.currency_code
   OR (p.status = 'failed') <> (p.failure_reason IS NOT NULL);

INSERT INTO checks (name, violations) SELECT 'refund: against the order''s own succeeded payment, not more than was paid', SUM(n) FROM (
  SELECT COUNT(*) AS n
  FROM refunds AS r JOIN orders AS o USING (order_id) JOIN payments AS p USING (payment_id)
  WHERE p.status <> 'succeeded' OR p.checkout_id <> o.checkout_id OR (o.is_cod AND p.order_id IS DISTINCT FROM o.order_id) OR r.amount > o.total_amount
     OR r.created_at < p.created_at OR (r.reason = 'return') <> (r.return_id IS NOT NULL) OR (r.reason = 'cancellation' AND (o.status <> 'cancelled' OR r.amount <> o.total_amount))
  UNION ALL
  -- A paid order that was cancelled, other than through a return, is refunded in full exactly once.
  SELECT COUNT(*) FROM orders AS o LEFT JOIN (SELECT order_id, COUNT(*) AS n FROM refunds WHERE reason = 'cancellation' GROUP BY order_id) AS r USING (order_id)
  WHERE COALESCE(r.n, 0) <> (o.status = 'cancelled' AND o.paid_at IS NOT NULL AND o.cancel_reason <> 'returned')::INT
) AS x;

-- =================================================================== parcels
INSERT INTO checks (name, violations) SELECT 'one shipment per order that was shipped, none for the others', COUNT(*)
FROM orders AS o LEFT JOIN (SELECT order_id, COUNT(*) AS n FROM shipments GROUP BY order_id) AS s USING (order_id)
WHERE COALESCE(s.n, 0) <> (o.shipped_at IS NOT NULL)::INT;

INSERT INTO checks (name, violations) SELECT 'shipment agrees with its order: times, status, carrier, cash to collect', COUNT(*)
FROM shipments AS s JOIN orders AS o USING (order_id)
WHERE s.picked_up_at IS DISTINCT FROM o.shipped_at OR s.delivered_at IS DISTINCT FROM o.delivered_at OR s.logistics_channel_id <> o.logistics_channel_id
   OR s.created_at >= s.picked_up_at OR s.created_at < COALESCE(CASE WHEN NOT o.is_cod THEN o.paid_at END, o.ordered_at)
   OR (s.status = 'delivered') <> (o.delivered_at IS NOT NULL) OR (s.cod_amount IS NOT NULL) <> o.is_cod OR s.cod_amount <> o.total_amount
   OR (o.status = 'shipped' AND s.status NOT IN ('in_transit', 'out_for_delivery', 'delivery_failed'))
   OR (o.cancel_reason = 'delivery_failed' AND s.status NOT IN ('delivery_failed', 'returning', 'returned_to_sender'))
   OR (o.cancel_reason = 'parcel_lost') <> (s.status = 'lost')
   OR (s.status IN ('returning', 'returned_to_sender') AND o.cancel_reason IS DISTINCT FROM 'delivery_failed')
   OR (s.fulfilment_centre_id IS NOT NULL) <> (s.handover_method = 'fulfilment_centre');

INSERT INTO checks (name, violations) SELECT 'tracking events: in time order, a possible path, from label to the shipment''s status', COUNT(*)
FROM (
  SELECT e.*, LAG(e.event_code) OVER w AS previous_code, LAG(e.event_at) OVER w AS previous_at, LEAD(e.tracking_event_id) OVER w AS next_id
  FROM shipment_tracking_events AS e WINDOW w AS (PARTITION BY e.shipment_id ORDER BY e.tracking_event_id)
) AS e JOIN shipments AS s USING (shipment_id)
WHERE e.event_at < e.previous_at
   OR (e.previous_code IS NULL AND (e.event_code <> 'label_created' OR e.event_at <> s.created_at))
   OR (e.event_code = 'picked_up' AND (e.previous_code <> 'label_created' OR e.event_at <> s.picked_up_at))
   OR (e.event_code = 'delivered' AND (e.event_at <> s.delivered_at OR e.previous_code <> 'out_for_delivery'))
   OR (e.previous_code IS NOT NULL AND (e.previous_code, e.event_code) NOT IN (
        ('label_created', 'picked_up'), ('picked_up', 'arrived_at_hub'), ('picked_up', 'out_for_delivery'), ('picked_up', 'lost'),
        ('arrived_at_hub', 'departed_hub'), ('arrived_at_hub', 'out_for_delivery'), ('arrived_at_hub', 'lost'), ('departed_hub', 'arrived_at_hub'), ('departed_hub', 'lost'),
        ('out_for_delivery', 'delivered'), ('out_for_delivery', 'delivery_attempt_failed'), ('delivery_attempt_failed', 'out_for_delivery'),
        ('delivery_attempt_failed', 'returning_to_sender'), ('returning_to_sender', 'returned_to_sender')))
   OR (e.next_id IS NULL AND s.status <> CASE e.event_code WHEN 'label_created' THEN 'pending_pickup' WHEN 'picked_up' THEN 'in_transit' WHEN 'arrived_at_hub' THEN 'in_transit'
         WHEN 'departed_hub' THEN 'in_transit' WHEN 'out_for_delivery' THEN 'out_for_delivery' WHEN 'delivery_attempt_failed' THEN 'delivery_failed'
         WHEN 'delivered' THEN 'delivered' WHEN 'returning_to_sender' THEN 'returning' WHEN 'returned_to_sender' THEN 'returned_to_sender' ELSE 'lost' END)
   OR (e.next_id IS NULL AND e.event_at <> s.updated_at);

INSERT INTO checks (name, violations) SELECT 'shipment: at least label and pickup scans; delivery attempts = times out for delivery', COUNT(*)
FROM shipments AS s LEFT JOIN (SELECT shipment_id, COUNT(*) AS n, COUNT(*) FILTER (WHERE event_code = 'out_for_delivery') AS attempts FROM shipment_tracking_events GROUP BY shipment_id) AS e USING (shipment_id)
WHERE COALESCE(e.n, 0) < 2 OR e.attempts <> s.delivery_attempts;

-- ================================================================ settlement
INSERT INTO checks (name, violations) SELECT 'exactly one settlement per completed order, none for any other', COUNT(*)
FROM orders AS o LEFT JOIN (SELECT order_id, COUNT(*) AS n FROM order_settlements GROUP BY order_id) AS s USING (order_id)
WHERE COALESCE(s.n, 0) <> (o.status = 'completed')::INT;

INSERT INTO checks (name, violations) SELECT 'settlement escrow formula, and escrow > 0', COUNT(*) FROM order_settlements
WHERE escrow_amount <> items_amount - shop_voucher_amount - refund_amount - commission_fee - service_fee - transaction_fee
                       + shipping_fee_paid_by_buyer + shipping_rebate_from_platform - actual_shipping_cost
   OR escrow_amount <= 0 OR LEAST(refund_amount, commission_fee, service_fee, transaction_fee) < 0;

INSERT INTO checks (name, violations) SELECT 'settlement takes its amounts from the order, its shipment and its refunded returns', COUNT(*)
FROM order_settlements AS s JOIN orders AS o USING (order_id) JOIN shipments AS sh USING (order_id)
LEFT JOIN (SELECT order_id, SUM(refund_amount) AS to_buyer FROM returns WHERE status = 'refunded' GROUP BY order_id) AS r USING (order_id)
WHERE s.shop_id <> o.shop_id OR s.currency_code <> o.currency_code OR s.items_amount <> o.items_amount OR s.shop_voucher_amount <> o.shop_voucher_amount
   OR s.shipping_fee_paid_by_buyer <> o.shipping_fee - o.shipping_discount_amount OR s.shipping_rebate_from_platform <> o.shipping_discount_amount
   OR s.actual_shipping_cost <> sh.shipping_cost OR s.released_at <> o.completed_at OR (s.refund_amount > 0) <> (COALESCE(r.to_buyer, 0) > 0)
   OR s.refund_amount >= s.items_amount - s.shop_voucher_amount;

INSERT INTO checks (name, violations) SELECT 'settlement fees: commission by market, category and shop type; service fee by programme; transaction fee by payment method', COUNT(*)
FROM order_settlements AS s
JOIN orders AS o USING (order_id)
JOIN shops AS sh ON sh.shop_id = o.shop_id
JOIN checkouts AS c USING (checkout_id)
JOIN payment_methods AS pm ON pm.payment_method_id = c.payment_method_id
JOIN (
  -- Commission line by line: the rate of the day of the order, on the units that were kept.
  SELECT i.order_id, SUM(cr.rate * i.unit_price * (i.quantity - COALESCE(ri.quantity, 0))) AS weighted_goods,
         SUM(i.unit_price * COALESCE(ri.quantity, 0)) AS returned_goods
  FROM order_items AS i
  JOIN orders AS o USING (order_id)
  JOIN shops AS sh ON sh.shop_id = o.shop_id
  JOIN markets AS m ON m.market_code = o.market_code
  JOIN products AS p ON p.product_id = i.product_id
  JOIN categories AS l3 ON l3.category_id = p.category_id
  JOIN categories AS l2 ON l2.category_id = l3.parent_category_id
  JOIN commission_rates AS cr ON cr.market_code = o.market_code AND cr.category_id = l2.parent_category_id AND cr.shop_type = sh.shop_type
       AND (o.ordered_at AT TIME ZONE m.timezone)::DATE >= cr.effective_from AND (cr.effective_to IS NULL OR (o.ordered_at AT TIME ZONE m.timezone)::DATE <= cr.effective_to)
  LEFT JOIN (SELECT ri.order_item_id, SUM(ri.quantity) AS quantity FROM return_items AS ri JOIN returns AS r USING (return_id) WHERE r.status = 'refunded' GROUP BY ri.order_item_id) AS ri USING (order_item_id)
  WHERE o.status = 'completed'
  GROUP BY i.order_id
) AS g USING (order_id)
LEFT JOIN (SELECT order_id, SUM(refund_amount) AS to_buyer FROM returns WHERE status = 'refunded' GROUP BY order_id) AS r USING (order_id)
WHERE s.commission_fee <> ROUND(g.weighted_goods * (s.items_amount - s.shop_voucher_amount) / s.items_amount, 2)
   OR s.refund_amount <> ROUND(g.returned_goods * (s.items_amount - s.shop_voucher_amount) / s.items_amount, 2)
   OR s.service_fee <> ROUND((CASE WHEN sh.in_free_shipping_programme THEN 0.03 ELSE 0 END + CASE WHEN sh.in_cashback_programme THEN 0.02 ELSE 0 END)
                             * (s.items_amount - s.shop_voucher_amount - s.refund_amount), 2)
   OR s.transaction_fee <> ROUND(pm.fee_rate * (o.total_amount - COALESCE(r.to_buyer, 0)), 2);

INSERT INTO checks (name, violations) SELECT 'each settlement is one order_income wallet transaction, of the escrow, at release', COUNT(*)
FROM order_settlements AS s
FULL JOIN (SELECT order_id, COUNT(*) AS n, MIN(amount) AS amount, MIN(created_at) AS created_at, MIN(shop_id) AS shop_id
           FROM shop_wallet_transactions WHERE transaction_type = 'order_income' GROUP BY order_id) AS w USING (order_id)
WHERE s.order_id IS NULL OR w.n IS DISTINCT FROM 1 OR w.amount <> s.escrow_amount OR w.created_at <> s.released_at OR w.shop_id <> s.shop_id;

INSERT INTO checks (name, violations) SELECT 'wallet ledger adds up to shops.wallet_balance', COUNT(*)
FROM shops AS s LEFT JOIN (SELECT shop_id, SUM(amount) AS balance FROM shop_wallet_transactions GROUP BY shop_id) AS w USING (shop_id)
WHERE s.wallet_balance <> COALESCE(w.balance, 0);

INSERT INTO checks (name, violations) SELECT 'wallet balance is never negative at any point', COUNT(*)
FROM (SELECT SUM(amount) OVER (PARTITION BY shop_id ORDER BY created_at, wallet_transaction_id) AS balance FROM shop_wallet_transactions) AS w
WHERE w.balance < 0;

INSERT INTO checks (name, violations) SELECT 'withdrawal: one wallet transaction of its amount; a failed one is given back', COUNT(*)
FROM shop_withdrawals AS d
LEFT JOIN (SELECT withdrawal_id, COUNT(*) AS n, MIN(amount) AS amount, MIN(created_at) AS created_at, MIN(shop_id) AS shop_id
           FROM shop_wallet_transactions WHERE transaction_type = 'withdrawal' GROUP BY withdrawal_id) AS w USING (withdrawal_id)
LEFT JOIN (SELECT shop_id, amount, created_at FROM shop_wallet_transactions WHERE transaction_type = 'adjustment') AS a ON a.shop_id = d.shop_id AND a.amount = d.amount AND a.created_at = d.updated_at
WHERE w.n IS DISTINCT FROM 1 OR w.amount <> -d.amount OR w.created_at <> d.requested_at OR w.shop_id <> d.shop_id
   OR (d.status = 'completed') <> (d.completed_at IS NOT NULL) OR (d.status = 'failed') <> (a.shop_id IS NOT NULL);

INSERT INTO checks (name, violations) SELECT 'ad credit bought from the wallet is a top-up of the same amount at the same moment', COUNT(*)
FROM shop_wallet_transactions AS w
LEFT JOIN ad_credit_transactions AS a ON a.shop_id = w.shop_id AND a.created_at = w.created_at AND a.amount = -w.amount AND a.transaction_type = 'top_up'
WHERE w.transaction_type = 'ad_top_up' AND a.ad_credit_transaction_id IS NULL;

-- =============================================================== advertising
INSERT INTO checks (name, violations) SELECT 'ad credit ledger adds up to shops.ad_credit_balance', COUNT(*)
FROM shops AS s LEFT JOIN (SELECT shop_id, SUM(amount) AS balance FROM ad_credit_transactions GROUP BY shop_id) AS w USING (shop_id)
WHERE s.ad_credit_balance <> COALESCE(w.balance, 0);

INSERT INTO checks (name, violations) SELECT 'ad credit balance is never negative at any point', COUNT(*)
FROM (SELECT SUM(amount) OVER (PARTITION BY shop_id ORDER BY created_at, ad_credit_transaction_id) AS balance FROM ad_credit_transactions) AS w
WHERE w.balance < 0;

INSERT INTO checks (name, violations) SELECT 'ad spend of each shop and day is one daily_spend transaction', COUNT(*)
FROM (
  SELECT k.shop_id, (c.clicked_at AT TIME ZONE m.timezone)::DATE AS day, SUM(c.cost) AS spend
  FROM ad_clicks AS c JOIN ads AS a USING (ad_id) JOIN ad_campaigns AS k USING (ad_campaign_id) JOIN shops AS s ON s.shop_id = k.shop_id JOIN markets AS m USING (market_code)
  GROUP BY 1, 2
) AS c
FULL JOIN (
  -- The row is written when the shop's day ends: a second earlier is still that day.
  SELECT t.shop_id, ((t.created_at - INTERVAL '1 second') AT TIME ZONE m.timezone)::DATE AS day, COUNT(*) AS n, -SUM(t.amount) AS spend
  FROM ad_credit_transactions AS t JOIN shops AS s USING (shop_id) JOIN markets AS m USING (market_code)
  WHERE t.transaction_type = 'daily_spend' GROUP BY 1, 2
) AS t USING (shop_id, day)
WHERE t.n IS DISTINCT FROM 1 OR c.spend IS DISTINCT FROM t.spend;

INSERT INTO checks (name, violations) SELECT 'ad_daily_stats clicks and spend = ad_clicks per ad, day and placement', COUNT(*)
FROM (
  SELECT c.ad_id, (c.clicked_at AT TIME ZONE m.timezone)::DATE AS stat_date, c.placement, COUNT(*) AS clicks, SUM(c.cost) AS spend
  FROM ad_clicks AS c JOIN ads AS a USING (ad_id) JOIN ad_campaigns AS k USING (ad_campaign_id) JOIN shops AS s ON s.shop_id = k.shop_id JOIN markets AS m USING (market_code)
  GROUP BY 1, 2, 3
) AS c
FULL JOIN ad_daily_stats AS d USING (ad_id, stat_date, placement)
WHERE c.clicks IS DISTINCT FROM d.clicks OR c.spend IS DISTINCT FROM d.spend OR d.impressions <= d.clicks OR d.orders > d.clicks;

INSERT INTO checks (name, violations) SELECT 'ad_daily_stats orders, items and sales = the lines credited to that day''s clicks', COUNT(*)
FROM ad_daily_stats AS d
FULL JOIN (
  SELECT c.ad_id, (c.clicked_at AT TIME ZONE m.timezone)::DATE AS stat_date, c.placement, COUNT(DISTINCT i.order_id) AS orders, SUM(i.quantity) AS items_sold, SUM(i.unit_price * i.quantity) AS sales_amount
  FROM order_items AS i JOIN ad_clicks AS c USING (ad_click_id) JOIN orders AS o USING (order_id) JOIN markets AS m USING (market_code)
  GROUP BY 1, 2, 3
) AS x USING (ad_id, stat_date, placement)
WHERE d.orders <> COALESCE(x.orders, 0) OR d.items_sold <> COALESCE(x.items_sold, 0) OR d.sales_amount <> COALESCE(x.sales_amount, 0) OR d.ad_id IS NULL;

INSERT INTO checks (name, violations) SELECT 'credited ad click: same user, ad of the product, within 7 days before the order', COUNT(*)
FROM order_items AS i JOIN orders AS o USING (order_id) JOIN ad_clicks AS c USING (ad_click_id) JOIN ads AS a USING (ad_id)
WHERE c.user_id <> o.user_id OR a.product_id <> i.product_id OR c.clicked_at > o.ordered_at OR c.clicked_at < o.ordered_at - INTERVAL '7 days';

INSERT INTO checks (name, violations) SELECT 'ad click: keyword of its ad, cost within the bid, placement of the campaign type, while the campaign ran', COUNT(*)
FROM ad_clicks AS c JOIN ads AS a USING (ad_id) JOIN ad_campaigns AS k USING (ad_campaign_id) LEFT JOIN ad_keywords AS w USING (ad_keyword_id)
WHERE (k.campaign_type = 'search') <> (c.ad_keyword_id IS NOT NULL) OR w.ad_id <> c.ad_id OR c.cost > w.bid_amount
   OR c.placement <> ALL (CASE k.campaign_type WHEN 'search' THEN ARRAY['search'] WHEN 'shop' THEN ARRAY['shop_page'] ELSE ARRAY['daily_discover', 'similar_products'] END)
   OR c.clicked_at < k.starts_at OR c.clicked_at > COALESCE(k.ends_at, 'infinity');

INSERT INTO checks (name, violations) SELECT 'most ad keywords are terms that buyers of the market search for (at least 60%)', (AVG((s.keyword IS NOT NULL)::INT) < 0.6)::INT
FROM ad_keywords AS w JOIN ads AS a USING (ad_id) JOIN ad_campaigns AS k USING (ad_campaign_id) JOIN shops AS sh USING (shop_id)
LEFT JOIN (SELECT DISTINCT market_code, keyword FROM search_keyword_daily) AS s ON s.market_code = sh.market_code AND s.keyword = LOWER(w.keyword);

-- ============================================================ stock and coins
INSERT INTO checks (name, violations) SELECT 'stock ledger adds up to inventory_levels.quantity_on_hand, in the same place', COUNT(*)
FROM inventory_levels AS l
FULL JOIN (SELECT variant_id, fulfilment_centre_id, SUM(quantity) AS on_hand FROM inventory_movements GROUP BY variant_id, fulfilment_centre_id) AS m
  ON m.variant_id = l.variant_id AND m.fulfilment_centre_id IS NOT DISTINCT FROM l.fulfilment_centre_id
WHERE l.quantity_on_hand IS DISTINCT FROM m.on_hand;

INSERT INTO checks (name, violations) SELECT 'stock is never negative at any point', COUNT(*)
FROM (SELECT SUM(quantity) OVER (PARTITION BY variant_id, fulfilment_centre_id ORDER BY created_at, movement_id) AS on_hand FROM inventory_movements) AS m
WHERE m.on_hand < 0;

INSERT INTO checks (name, violations) SELECT 'every order line has its sale movement; cancellations and returns give back what was taken', COUNT(*)
FROM order_items AS i JOIN orders AS o USING (order_id)
LEFT JOIN (
  SELECT order_item_id, COUNT(*) FILTER (WHERE movement_type = 'sale') AS sales, SUM(quantity) FILTER (WHERE movement_type = 'sale') AS sold,
         MIN(created_at) FILTER (WHERE movement_type = 'sale') AS sold_at, COALESCE(SUM(quantity) FILTER (WHERE movement_type = 'cancellation'), 0) AS released,
         COALESCE(SUM(quantity) FILTER (WHERE movement_type = 'return'), 0) AS returned, MIN(variant_id) AS variant_id, MAX(variant_id) AS last_variant_id
  FROM inventory_movements WHERE order_item_id IS NOT NULL GROUP BY order_item_id
) AS m USING (order_item_id)
WHERE m.sales IS DISTINCT FROM 1 OR m.sold <> -i.quantity OR m.sold_at <> o.ordered_at OR m.variant_id <> i.variant_id OR m.last_variant_id <> i.variant_id
   OR m.released NOT IN (0, i.quantity) OR m.returned > i.quantity OR (m.released > 0 AND o.status <> 'cancelled')
   OR (o.status = 'cancelled' AND o.shipped_at IS NULL AND m.released <> i.quantity);

INSERT INTO checks (name, violations) SELECT 'stock of a platform-fulfilled shop is in a fulfilment centre of its market, other stock with the seller', COUNT(*)
FROM inventory_levels AS l JOIN product_variants AS v USING (variant_id) JOIN products AS p USING (product_id) JOIN shops AS s USING (shop_id)
LEFT JOIN fulfilment_centres AS fc USING (fulfilment_centre_id)
WHERE (s.fulfilment_type = 'platform') <> (l.fulfilment_centre_id IS NOT NULL) OR fc.market_code <> s.market_code;

INSERT INTO checks (name, violations) SELECT 'coin ledger adds up to users.coin_balance', COUNT(*)
FROM users AS u LEFT JOIN (SELECT user_id, SUM(coins) AS balance FROM coin_transactions GROUP BY user_id) AS c USING (user_id)
WHERE u.coin_balance <> COALESCE(c.balance, 0);

INSERT INTO checks (name, violations) SELECT 'coin balance is never negative at any point', COUNT(*)
FROM (SELECT SUM(coins) OVER (PARTITION BY user_id ORDER BY created_at, coin_transaction_id) AS balance FROM coin_transactions) AS c
WHERE c.balance < 0;

INSERT INTO checks (name, violations) SELECT 'coins redeemed on an order = its spent_order transaction; a cancelled order gives them back', COUNT(*)
FROM orders AS o
LEFT JOIN (SELECT order_id, -SUM(coins) FILTER (WHERE transaction_type = 'spent_order') AS spent, SUM(coins) FILTER (WHERE transaction_type = 'refunded') AS given_back,
                  COUNT(*) FILTER (WHERE transaction_type = 'earned_order') AS earned
           FROM coin_transactions WHERE order_id IS NOT NULL GROUP BY order_id) AS c USING (order_id)
WHERE (o.coins_redeemed_amount > 0) <> (COALESCE(c.spent, 0) > 0)
   OR (COALESCE(c.spent, 0) > 0 AND COALESCE(c.given_back, 0) <> CASE WHEN o.status = 'cancelled' THEN c.spent ELSE 0 END)
   OR (COALESCE(c.earned, 0) > 0 AND o.status <> 'completed') OR COALESCE(c.earned, 0) > 1;

-- ========================================================== shops and listings
INSERT INTO checks (name, violations) SELECT 'shop rating and follower counters = published reviews and active follows', COUNT(*)
FROM shops AS s
LEFT JOIN (SELECT shop_id, COUNT(*) AS n, ROUND(AVG(rating), 2) AS average FROM product_reviews WHERE status = 'published' GROUP BY shop_id) AS r USING (shop_id)
LEFT JOIN (SELECT shop_id, COUNT(*) AS n FROM shop_follows WHERE is_active GROUP BY shop_id) AS f USING (shop_id)
WHERE s.rating_count <> COALESCE(r.n, 0) OR s.rating_average IS DISTINCT FROM r.average OR s.follower_count <> COALESCE(f.n, 0);

INSERT INTO checks (name, violations) SELECT 'shop and product status = the last row of their status history', SUM(n) FROM (
  SELECT COUNT(*) AS n FROM shops AS s
  LEFT JOIN (SELECT DISTINCT ON (shop_id) shop_id, to_status FROM shop_status_history ORDER BY shop_id, changed_at DESC, status_change_id DESC) AS h USING (shop_id)
  WHERE h.to_status IS DISTINCT FROM s.status
  UNION ALL
  SELECT COUNT(*) FROM products AS p
  LEFT JOIN (SELECT DISTINCT ON (product_id) product_id, to_status FROM product_status_history ORDER BY product_id, changed_at DESC, status_change_id DESC) AS h USING (product_id)
  WHERE h.to_status IS DISTINCT FROM p.status OR (p.listed_at IS NULL) <> (p.status IN ('draft', 'pending_review'))
) AS x;

INSERT INTO checks (name, violations) SELECT 'variant price = the last price in its history', COUNT(*)
FROM product_variants AS v
LEFT JOIN (SELECT DISTINCT ON (variant_id) variant_id, new_price FROM product_price_history ORDER BY variant_id, changed_at DESC, price_change_id DESC) AS h USING (variant_id)
WHERE h.new_price IS DISTINCT FROM v.price OR v.price > v.original_price;

INSERT INTO checks (name, violations) SELECT 'penalty points: a banned listing has them; order points are for late or unfulfilled orders, in the right quarter', SUM(n) FROM (
  SELECT COUNT(*) AS n FROM products AS p LEFT JOIN shop_penalty_points AS x ON x.product_id = p.product_id WHERE p.status = 'banned' AND x.penalty_id IS NULL
  UNION ALL
  SELECT COUNT(*) FROM shop_penalty_points AS x JOIN shops AS s USING (shop_id) JOIN markets AS m USING (market_code) LEFT JOIN orders AS o USING (order_id)
  WHERE x.quarter <> TO_CHAR(x.issued_at AT TIME ZONE m.timezone, 'YYYY"-Q"Q') OR o.shop_id <> x.shop_id
     OR (x.violation_type = 'late_shipment' AND (o.shipped_at IS NULL OR o.shipped_at <= o.ship_by_at OR x.issued_at < o.shipped_at))
     OR (x.violation_type = 'non_fulfilment' AND (o.cancel_reason IS NULL OR o.cancel_reason NOT IN ('out_of_stock', 'not_shipped') OR x.issued_at < o.cancelled_at))
     OR (x.violation_type IN ('late_shipment', 'non_fulfilment')) <> (x.order_id IS NOT NULL)
) AS x;

-- ==================================================================== returns
INSERT INTO checks (name, violations) SELECT 'return: after delivery, before completion, by the buyer; refunded ones have their refund', COUNT(*)
FROM returns AS r JOIN orders AS o USING (order_id)
LEFT JOIN (SELECT return_id, COUNT(*) AS n, SUM(amount) AS amount, MIN(created_at) AS created_at FROM refunds GROUP BY return_id) AS f USING (return_id)
LEFT JOIN (SELECT ri.return_id, COUNT(*) AS n, BOOL_OR(ri.quantity > i.quantity OR i.order_id <> r2.order_id) AS wrong
           FROM return_items AS ri JOIN order_items AS i USING (order_item_id) JOIN returns AS r2 USING (return_id) GROUP BY ri.return_id) AS ri USING (return_id)
WHERE r.user_id <> o.user_id OR r.requested_at < o.delivered_at OR o.delivered_at IS NULL OR r.requested_at > COALESCE(o.completed_at, 'infinity') OR r.resolved_at < r.requested_at
   OR (r.status IN ('refunded', 'rejected', 'cancelled')) <> (r.resolved_at IS NOT NULL) OR (r.status = 'refunded') <> (r.refund_amount > 0)
   OR COALESCE(f.n, 0) <> (r.status = 'refunded')::INT OR f.amount <> r.refund_amount OR f.created_at < r.resolved_at
   OR (r.status IN ('requested', 'accepted', 'disputed') AND o.status <> 'delivered') OR (r.status = 'disputed' AND NOT r.is_disputed)
   OR COALESCE(ri.n, 0) = 0 OR ri.wrong;

-- ==================================================================== funnel
INSERT INTO checks (name, violations) SELECT 'traffic funnel: impressions > page views >= visitors > add-to-carts', COUNT(*) FROM product_daily_traffic
WHERE NOT (impressions > page_views AND page_views >= unique_visitors AND unique_visitors > add_to_carts AND add_to_carts >= 0 AND likes >= 0);

INSERT INTO checks (name, violations) SELECT 'a product ordered on a day has traffic that day, and no more units than add-to-carts', COUNT(*)
FROM (
  SELECT i.product_id, (o.ordered_at AT TIME ZONE m.timezone)::DATE AS traffic_date, SUM(i.quantity) AS units
  FROM order_items AS i JOIN orders AS o USING (order_id) JOIN markets AS m USING (market_code) GROUP BY 1, 2
) AS s LEFT JOIN product_daily_traffic AS t USING (product_id, traffic_date)
WHERE t.product_id IS NULL OR s.units > t.add_to_carts;

-- ====================================================== no event before its cause
INSERT INTO checks (name, violations) SELECT 'order after the user signed up, the shop was verified, the product listed and the variant created', COUNT(*)
FROM order_items AS i JOIN orders AS o USING (order_id) JOIN users AS u USING (user_id) JOIN shops AS s ON s.shop_id = o.shop_id
JOIN products AS p ON p.product_id = i.product_id JOIN product_variants AS v ON v.variant_id = i.variant_id
JOIN user_addresses AS a ON a.address_id = o.shipping_address_id
WHERE o.ordered_at < u.created_at OR o.ordered_at < s.joined_at OR p.listed_at IS NULL OR o.ordered_at < p.listed_at OR o.ordered_at < v.created_at
   OR a.user_id <> o.user_id OR o.ordered_at < a.created_at;

INSERT INTO checks (name, violations) SELECT 'no order of a shop or product after it closed, was suspended, went on holiday, was delisted or banned', SUM(n) FROM (
  SELECT COUNT(*) AS n FROM orders AS o JOIN shop_status_history AS h USING (shop_id)
  WHERE (h.to_status IN ('closed', 'suspended', 'on_holiday') AND o.ordered_at >= h.changed_at) OR (h.from_status = 'pending_review' AND o.ordered_at < h.changed_at)
  UNION ALL
  SELECT COUNT(*) FROM order_items AS i JOIN orders AS o USING (order_id) JOIN product_status_history AS h USING (product_id)
  WHERE h.to_status IN ('delisted', 'banned') AND o.ordered_at >= h.changed_at
) AS x;

INSERT INTO checks (name, violations) SELECT 'shop after its owner, product after its shop, listing after creation, variant after product', SUM(n) FROM (
  SELECT COUNT(*) AS n FROM shops AS s JOIN users AS u ON u.user_id = s.owner_user_id WHERE s.joined_at < u.created_at OR u.market_code <> s.market_code OR NOT u.is_seller
  UNION ALL SELECT COUNT(*) FROM users AS u WHERE u.is_seller AND NOT EXISTS (SELECT 1 FROM shops AS s WHERE s.owner_user_id = u.user_id)
  UNION ALL SELECT COUNT(*) FROM products AS p JOIN shops AS s USING (shop_id) WHERE p.created_at < s.joined_at OR p.listed_at < p.created_at
  UNION ALL SELECT COUNT(*) FROM product_variants AS v JOIN products AS p USING (product_id) WHERE v.created_at < p.created_at
  UNION ALL SELECT COUNT(*) FROM user_addresses AS a JOIN users AS u USING (user_id) WHERE a.created_at < u.created_at OR a.market_code <> u.market_code
  UNION ALL SELECT COUNT(*) FROM shop_staff AS t JOIN shops AS s USING (shop_id) JOIN users AS u ON u.user_id = t.user_id WHERE t.created_at < s.joined_at OR t.created_at < u.created_at
) AS x;

INSERT INTO checks (name, violations) SELECT 'review after the order completed, by its buyer, for its product and shop', COUNT(*)
FROM product_reviews AS r JOIN order_items AS i USING (order_item_id) JOIN orders AS o USING (order_id)
WHERE o.completed_at IS NULL OR r.created_at < o.completed_at OR r.user_id <> o.user_id OR r.product_id <> i.product_id OR r.shop_id <> o.shop_id OR r.seller_replied_at < r.created_at;

INSERT INTO checks (name, violations) SELECT 'chat, ticket, follow, claim, click, cart and check-in after the accounts they involve existed', SUM(n) FROM (
  SELECT COUNT(*) AS n FROM chat_conversations AS c JOIN users AS u USING (user_id) JOIN shops AS s USING (shop_id) LEFT JOIN orders AS o USING (order_id)
  WHERE c.started_at < u.created_at OR c.started_at < s.joined_at OR c.started_at < o.ordered_at OR c.last_message_at < c.started_at OR o.shop_id <> c.shop_id OR o.user_id <> c.user_id
     OR (c.shop_messages > 0) <> (c.first_response_seconds IS NOT NULL)
  UNION ALL SELECT COUNT(*) FROM support_tickets AS t JOIN users AS u USING (user_id) LEFT JOIN orders AS o USING (order_id) LEFT JOIN shops AS s ON s.shop_id = t.shop_id
  WHERE t.created_at < u.created_at OR t.created_at < o.ordered_at OR t.created_at < s.joined_at OR t.first_response_at < t.created_at OR t.resolved_at < t.first_response_at
  UNION ALL SELECT COUNT(*) FROM shop_follows AS f JOIN users AS u USING (user_id) JOIN shops AS s USING (shop_id) WHERE f.created_at < u.created_at OR f.created_at < s.joined_at OR u.market_code <> s.market_code
  UNION ALL SELECT COUNT(*) FROM voucher_claims AS c JOIN users AS u USING (user_id) JOIN vouchers AS v USING (voucher_id)
  WHERE c.claimed_at < u.created_at OR c.claimed_at < v.starts_at OR c.claimed_at > v.ends_at OR u.market_code <> v.market_code
  UNION ALL SELECT COUNT(*) FROM ad_clicks AS c JOIN users AS u USING (user_id) JOIN ads AS a USING (ad_id) WHERE c.clicked_at < u.created_at OR c.clicked_at < a.created_at
  UNION ALL SELECT COUNT(*) FROM carts AS c JOIN users AS u USING (user_id) WHERE c.created_at < u.created_at OR c.updated_at < c.created_at
  UNION ALL SELECT COUNT(*) FROM coin_transactions AS c JOIN users AS u USING (user_id) WHERE c.created_at < u.created_at
  UNION ALL SELECT COUNT(*) FROM affiliate_conversions AS c JOIN affiliates AS a USING (affiliate_id) JOIN orders AS o USING (order_id)
  WHERE c.clicked_at < a.joined_at OR c.clicked_at > o.ordered_at OR o.source <> 'affiliate' OR a.market_code <> o.market_code
  UNION ALL SELECT COUNT(*) FROM order_items AS i JOIN orders AS o USING (order_id) JOIN live_sessions AS l USING (live_session_id)
  WHERE l.shop_id <> o.shop_id OR o.ordered_at < l.started_at OR o.ordered_at > COALESCE(l.ended_at, 'infinity') OR o.source <> 'live'
  UNION ALL SELECT COUNT(*) FROM checkouts AS c JOIN carts AS k USING (cart_id) WHERE k.user_id <> c.user_id OR k.created_at > c.created_at OR k.status <> 'checked_out'
) AS x;

INSERT INTO checks (name, violations) SELECT 'order during a platform campaign of its market when a line is sold at its price; source says so', COUNT(*)
FROM order_items AS i JOIN orders AS o USING (order_id) JOIN platform_campaigns AS k USING (campaign_id)
WHERE k.market_code <> o.market_code OR o.ordered_at < k.starts_at OR o.ordered_at >= k.ends_at OR o.source NOT IN ('campaign', 'ads', 'affiliate', 'live');

INSERT INTO checks (name, violations) SELECT 'nothing is dated in the future', SUM(n) FROM (
  SELECT COUNT(*) AS n FROM orders WHERE GREATEST(ordered_at, paid_at, shipped_at, delivered_at, completed_at, cancelled_at) > NOW()
  UNION ALL SELECT COUNT(*) FROM order_status_history WHERE changed_at > NOW()
  UNION ALL SELECT COUNT(*) FROM shipment_tracking_events WHERE event_at > NOW()
  UNION ALL SELECT COUNT(*) FROM payments WHERE created_at > NOW() OR updated_at > NOW()
  UNION ALL SELECT COUNT(*) FROM shop_wallet_transactions WHERE created_at > NOW()
  UNION ALL SELECT COUNT(*) FROM inventory_movements WHERE created_at > NOW()
  UNION ALL SELECT COUNT(*) FROM coin_transactions WHERE created_at > NOW()
  UNION ALL SELECT COUNT(*) FROM ad_clicks WHERE clicked_at > NOW()
  UNION ALL SELECT COUNT(*) FROM ad_credit_transactions WHERE created_at > NOW()
  UNION ALL SELECT COUNT(*) FROM product_reviews WHERE created_at > NOW() OR seller_replied_at > NOW()
  UNION ALL SELECT COUNT(*) FROM users WHERE created_at > NOW() OR updated_at > NOW()
  UNION ALL SELECT COUNT(*) FROM returns WHERE requested_at > NOW() OR resolved_at > NOW()
  UNION ALL SELECT COUNT(*) FROM refunds WHERE created_at > NOW()
  UNION ALL SELECT COUNT(*) FROM shop_withdrawals WHERE requested_at > NOW() OR completed_at > NOW()
  UNION ALL SELECT COUNT(*) FROM voucher_claims WHERE claimed_at > NOW()
  UNION ALL SELECT COUNT(*) FROM chat_conversations WHERE last_message_at > NOW()
  UNION ALL SELECT COUNT(*) FROM support_tickets WHERE GREATEST(created_at, first_response_at, resolved_at) > NOW()
  UNION ALL SELECT COUNT(*) FROM shop_penalty_points WHERE issued_at > NOW()
  UNION ALL SELECT COUNT(*) FROM product_price_history WHERE changed_at > NOW()
  UNION ALL SELECT COUNT(*) FROM product_status_history WHERE changed_at > NOW()
  UNION ALL SELECT COUNT(*) FROM shop_status_history WHERE changed_at > NOW()
  UNION ALL SELECT COUNT(*) FROM campaign_products WHERE created_at > NOW()
) AS x;

-- ============================================================== foreign keys
INSERT INTO checks (name, violations) SELECT 'every foreign key is validated (111 of them), every table has rows', SUM(n) FROM (
  SELECT COUNT(*) AS n FROM pg_constraint WHERE contype = 'f' AND connamespace = 'public'::REGNAMESPACE AND NOT convalidated
  UNION ALL SELECT GREATEST(0, 111 - COUNT(*)) FROM pg_constraint WHERE contype = 'f' AND connamespace = 'public'::REGNAMESPACE
  -- cdc_heartbeat is the CDC connector's own row, not one of the marketplace's tables.
  UNION ALL SELECT COUNT(*) FROM pg_class WHERE relnamespace = 'public'::REGNAMESPACE AND relkind = 'r' AND relname <> 'cdc_heartbeat' AND reltuples <= 0
  UNION ALL SELECT ABS(58 - COUNT(*)) FROM pg_class WHERE relnamespace = 'public'::REGNAMESPACE AND relkind = 'r' AND relname <> 'cdc_heartbeat'
) AS x;

-- ================================================= sizes and shares of the seed
-- The scale the seed ran at, which 99-finish.sql left as a database setting.
-- The targets are those of SEED_SCALE=1 times the scale, with the minimums
-- the seed applies at very small scales; a count passes within 20% of its target.
CREATE TEMP TABLE targets AS
SELECT s.scale, GREATEST(5000, 1000000 * s.scale) AS checkouts, GREATEST(5000, 400000 * s.scale) AS users, GREATEST(120, 6000 * s.scale) AS shops,
       GREATEST(3000, 180000 * s.scale) AS products
FROM (SELECT COALESCE(NULLIF(CURRENT_SETTING('marketplace.seed_scale', TRUE), ''), '1')::NUMERIC AS scale) AS s;

INSERT INTO checks (name, violations)
SELECT 'row count within 20% of target: ' || c.what || ' (' || c.actual || ' for ' || ROUND(c.target) || ')', (c.actual NOT BETWEEN 0.8 * c.target AND 1.2 * c.target)::INT
FROM targets AS t CROSS JOIN LATERAL (VALUES
  ('users', (SELECT COUNT(*) FROM users), t.users), ('shops', (SELECT COUNT(*) FROM shops), t.shops), ('products', (SELECT COUNT(*) FROM products), t.products),
  ('product_variants', (SELECT COUNT(*) FROM product_variants), t.products * 420 / 180), ('brands', (SELECT COUNT(*) FROM brands), 1200),
  ('categories level 1', (SELECT COUNT(*) FROM categories WHERE level = 1), 16), ('categories level 2', (SELECT COUNT(*) FROM categories WHERE level = 2), 110),
  ('categories level 3', (SELECT COUNT(*) FROM categories WHERE level = 3), 380), ('checkouts', (SELECT COUNT(*) FROM checkouts), t.checkouts),
  ('orders', (SELECT COUNT(*) FROM orders), t.checkouts * 1.3), ('order_items', (SELECT COUNT(*) FROM order_items), t.checkouts * 2.4),
  ('ad_clicks', (SELECT COUNT(*) FROM ad_clicks), t.checkouts * 2.5)) AS c(what, actual, target);

-- 25 to 30 million rows in all at scale 1: passes from 20% below the lower figure to 20% above the higher.
-- The tables that are the same size at every scale are left out of the count: the reference tables,
-- the platform's campaigns, and the daily lists of exchange rates and most searched terms.
INSERT INTO checks (name, violations)
SELECT 'row count of all tables that scale between 20 and 36 million times the scale (' || n.actual || ', and ' || n.fixed || ' in tables that do not scale)',
       (n.actual NOT BETWEEN 20 * t.checkouts AND 36 * t.checkouts)::INT
FROM targets AS t CROSS JOIN (
  SELECT SUM(x.n) FILTER (WHERE NOT x.is_fixed) AS actual, SUM(x.n) FILTER (WHERE x.is_fixed) AS fixed
  FROM (
    SELECT (XPATH('/row/n/text()', QUERY_TO_XML(FORMAT('SELECT COUNT(*) AS n FROM %I', c.relname), TRUE, TRUE, '')))[1]::TEXT::BIGINT AS n,
           c.relname IN ('markets', 'exchange_rates', 'categories', 'brands', 'logistics_channels', 'payment_methods', 'commission_rates', 'fulfilment_centres',
                         'platform_campaigns', 'search_keyword_daily') AS is_fixed
    FROM pg_class AS c WHERE c.relnamespace = 'public'::REGNAMESPACE AND c.relkind = 'r'
  ) AS x
) AS n;

-- Shares the brief asks for. Each row is one figure with the range it has to
-- fall in; a figure outside its range counts as one violation.
INSERT INTO checks (name, violations)
SELECT 'share: ' || f.what || ' = ' || ROUND(f.actual::NUMERIC, 4) || ' (' || f.low || ' to ' || f.high || ')', (f.actual IS NULL OR f.actual NOT BETWEEN f.low AND f.high)::INT
FROM (
  SELECT 'orders per checkout' AS what, (SELECT COUNT(*) FROM orders)::FLOAT8 / (SELECT COUNT(*) FROM checkouts) AS actual, 1.2 AS low, 1.4 AS high
  UNION ALL SELECT 'orders that end cancelled', AVG((status = 'cancelled')::INT), 0.075, 0.105 FROM orders WHERE ordered_at < NOW() - INTERVAL '30 days'
  UNION ALL SELECT 'cash on delivery in ' || o.market_code, AVG(o.is_cod::INT), x.share - 0.04, x.share + 0.04
            FROM orders AS o JOIN (VALUES ('VN', 0.55), ('PH', 0.60), ('ID', 0.35), ('TH', 0.40), ('MY', 0.20), ('SG', 0.03)) AS x(market_code, share) USING (market_code) GROUP BY o.market_code, x.share
  UNION ALL SELECT 'orders in ' || o.market_code, COUNT(*)::FLOAT8 / (SELECT COUNT(*) FROM orders), x.share - 0.02, x.share + 0.02
            FROM orders AS o JOIN (VALUES ('ID', 0.34), ('VN', 0.20), ('TH', 0.15), ('PH', 0.14), ('MY', 0.11), ('SG', 0.06)) AS x(market_code, share) USING (market_code) GROUP BY o.market_code, x.share
  UNION ALL SELECT 'cash-on-delivery parcels refused', AVG((o.cancel_reason IS NOT DISTINCT FROM 'delivery_failed')::INT), 0.06, 0.10
            FROM orders AS o WHERE o.is_cod AND o.shipped_at < NOW() - INTERVAL '30 days' AND o.cancel_reason IS DISTINCT FROM 'parcel_lost'
  UNION ALL SELECT 'delivered orders with a return request', (SELECT COUNT(*) FROM returns)::FLOAT8 / (SELECT COUNT(*) FROM orders WHERE delivered_at IS NOT NULL), 0.02, 0.04
  UNION ALL SELECT 'return requests that were disputed', AVG(is_disputed::INT), 0.14, 0.26 FROM returns
  UNION ALL SELECT 'orders shipped after ship_by_at', AVG((shipped_at > ship_by_at)::INT), 0.03, 0.12 FROM orders WHERE shipped_at IS NOT NULL
  UNION ALL SELECT 'scans per parcel', (SELECT COUNT(*) FROM shipment_tracking_events)::FLOAT8 / (SELECT COUNT(*) FROM shipments), 4.0, 5.0
  UNION ALL SELECT 'lines of completed orders that are reviewed', (SELECT COUNT(*) FROM product_reviews)::FLOAT8 / (SELECT COUNT(*) FROM order_items AS i JOIN orders AS o USING (order_id) WHERE o.status = 'completed'), 0.20, 0.30
  UNION ALL SELECT 'reviews with 4 or 5 stars', AVG((rating >= 4)::INT), 0.70, 0.92 FROM product_reviews
  UNION ALL SELECT 'shops of type ' || s.shop_type, COUNT(*)::FLOAT8 / (SELECT COUNT(*) FROM shops), x.share * 0.6, x.share * 1.5
            FROM shops AS s JOIN (VALUES ('standard', 0.88), ('preferred', 0.09), ('mall', 0.03)) AS x(shop_type, share) USING (shop_type) GROUP BY s.shop_type, x.share
  UNION ALL SELECT 'cross-border shops', AVG(is_cross_border::INT), 0.05, 0.11 FROM shops
  UNION ALL SELECT 'active shops', AVG((status = 'active')::INT), 0.85, 0.95 FROM shops
  UNION ALL SELECT 'active shops that advertise', (SELECT COUNT(DISTINCT shop_id) FROM ad_campaigns)::FLOAT8 / (SELECT COUNT(*) FROM shops WHERE status = 'active'), 0.14, 0.26
  UNION ALL SELECT 'sales made by the largest 3% of shops', (SELECT SUM(x.sales) FILTER (WHERE x.position <= 0.03 * x.n) / SUM(x.sales)
              FROM (SELECT SUM(items_amount * r.usd_rate) AS sales, ROW_NUMBER() OVER (ORDER BY SUM(items_amount * r.usd_rate) DESC) AS position, (SELECT COUNT(*) FROM shops) AS n
                    FROM orders AS o JOIN (SELECT currency_code, AVG(usd_rate) AS usd_rate FROM exchange_rates GROUP BY currency_code) AS r USING (currency_code) GROUP BY shop_id) AS x), 0.35, 0.65
  UNION ALL SELECT 'buyers with a single checkout', AVG((n = 1)::INT), 0.25, 0.60 FROM (SELECT COUNT(*) AS n FROM checkouts GROUP BY user_id) AS b
  UNION ALL SELECT 'checkouts made by the busiest 10% of buyers', (SELECT SUM(b.n) FILTER (WHERE b.position <= 0.1 * b.buyers) / SUM(b.n)
              FROM (SELECT COUNT(*) AS n, ROW_NUMBER() OVER (ORDER BY COUNT(*) DESC) AS position, COUNT(*) OVER () AS buyers FROM checkouts GROUP BY user_id) AS b), 0.30, 0.70
  UNION ALL SELECT 'ad spend as a share of sales', (SELECT SUM(c.cost * r.usd_rate) FROM ad_clicks AS c JOIN ads USING (ad_id) JOIN ad_campaigns USING (ad_campaign_id) JOIN shops AS s USING (shop_id)
              JOIN markets AS m USING (market_code) JOIN (SELECT currency_code, AVG(usd_rate) AS usd_rate FROM exchange_rates GROUP BY currency_code) AS r USING (currency_code))
            / (SELECT SUM(o.items_amount * r.usd_rate) FROM orders AS o JOIN (SELECT currency_code, AVG(usd_rate) AS usd_rate FROM exchange_rates GROUP BY currency_code) AS r USING (currency_code)), 0.02, 0.03
  UNION ALL SELECT 'ad spend as a share of sales in the last 120 days', (SELECT SUM(c.cost * r.usd_rate) FROM ad_clicks AS c JOIN ads USING (ad_id) JOIN ad_campaigns USING (ad_campaign_id) JOIN shops AS s USING (shop_id)
              JOIN markets AS m USING (market_code) JOIN (SELECT currency_code, AVG(usd_rate) AS usd_rate FROM exchange_rates GROUP BY currency_code) AS r USING (currency_code) WHERE c.clicked_at >= NOW() - INTERVAL '120 days')
            / (SELECT SUM(o.items_amount * r.usd_rate) FROM orders AS o JOIN (SELECT currency_code, AVG(usd_rate) AS usd_rate FROM exchange_rates GROUP BY currency_code) AS r USING (currency_code) WHERE o.ordered_at >= NOW() - INTERVAL '120 days'), 0.018, 0.034
  UNION ALL SELECT 'service fees as a share of the settled goods', SUM(s.service_fee * r.usd_rate) / SUM(s.items_amount * r.usd_rate), 0.015, 0.032
            FROM order_settlements AS s JOIN (SELECT currency_code, AVG(usd_rate) AS usd_rate FROM exchange_rates GROUP BY currency_code) AS r USING (currency_code)
  UNION ALL SELECT 'commission as a share of the settled goods', SUM(s.commission_fee * r.usd_rate) / SUM(s.items_amount * r.usd_rate), 0.04, 0.09
            FROM order_settlements AS s JOIN (SELECT currency_code, AVG(usd_rate) AS usd_rate FROM exchange_rates GROUP BY currency_code) AS r USING (currency_code)
  UNION ALL SELECT 'transaction fees as a share of the settled goods', SUM(s.transaction_fee * r.usd_rate) / SUM(s.items_amount * r.usd_rate), 0.01, 0.03
            FROM order_settlements AS s JOIN (SELECT currency_code, AVG(usd_rate) AS usd_rate FROM exchange_rates GROUP BY currency_code) AS r USING (currency_code)
  UNION ALL SELECT 'ad click-through rate', SUM(clicks)::FLOAT8 / SUM(impressions), 0.01, 0.04 FROM ad_daily_stats
  UNION ALL SELECT 'ad clicks that led to an order', (SELECT COUNT(DISTINCT ad_click_id) FROM order_items)::FLOAT8 / (SELECT COUNT(*) FROM ad_clicks), 0.02, 0.08
  UNION ALL SELECT 'search ads convert better than discovery ads (ratio)',
            (SELECT SUM(orders) FILTER (WHERE placement = 'search')::FLOAT8 / SUM(clicks) FILTER (WHERE placement = 'search')
                  / (SUM(orders) FILTER (WHERE placement IN ('daily_discover', 'similar_products'))::FLOAT8 / SUM(clicks) FILTER (WHERE placement IN ('daily_discover', 'similar_products'))) FROM ad_daily_stats), 1.2, 4
  UNION ALL SELECT 'orders per product visitor', (SELECT COUNT(*) FROM order_items)::FLOAT8 / (SELECT SUM(unique_visitors) FROM product_daily_traffic), 0.01, 0.05
  UNION ALL SELECT 'orders on 11.11 against a normal day (multiple)', (SELECT d.n / NULLIF(a.n, 0) FROM
              (SELECT COUNT(*)::FLOAT8 / NULLIF(COUNT(DISTINCT market_code), 0) AS n FROM orders AS o JOIN markets AS m USING (market_code) WHERE TO_CHAR(o.ordered_at AT TIME ZONE m.timezone, 'MMDD') = '1111') AS d,
              (SELECT COUNT(*)::FLOAT8 / NULLIF(COUNT(DISTINCT market_code), 0) / 5 AS n FROM orders AS o JOIN markets AS m USING (market_code) WHERE TO_CHAR(o.ordered_at AT TIME ZONE m.timezone, 'MMDD') BETWEEN '1103' AND '1107') AS a), 3, 9
  UNION ALL SELECT 'orders during a platform campaign with source campaign', AVG((o.source = 'campaign')::INT), 0.5, 0.95
            FROM orders AS o JOIN platform_campaigns AS k ON k.market_code = o.market_code AND o.ordered_at >= k.starts_at AND o.ordered_at < k.ends_at AND k.campaign_type = 'double_day'
  UNION ALL SELECT 'orders placed between 18:00 and 24:00 against 06:00 to 12:00 (multiple)',
            (SELECT COUNT(*) FILTER (WHERE EXTRACT(HOUR FROM o.ordered_at AT TIME ZONE m.timezone) >= 18)::FLOAT8 / COUNT(*) FILTER (WHERE EXTRACT(HOUR FROM o.ordered_at AT TIME ZONE m.timezone) BETWEEN 6 AND 11)
             FROM orders AS o JOIN markets AS m USING (market_code)), 1.3, 4
  UNION ALL SELECT 'orders of the last quarter against the first (multiple)',
            (SELECT COUNT(*) FILTER (WHERE ordered_at >= NOW() - INTERVAL '91 days')::FLOAT8 / COUNT(*) FILTER (WHERE ordered_at < NOW() - INTERVAL '274 days') FROM orders), 1.1, 2.2
  UNION ALL SELECT 'median chat response of standard shops against preferred and mall (multiple)',
            (SELECT PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY c.first_response_seconds) FILTER (WHERE s.shop_type = 'standard')
                  / PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY c.first_response_seconds) FILTER (WHERE s.shop_type <> 'standard')
             FROM chat_conversations AS c JOIN shops AS s USING (shop_id)), 3, 50
) AS f;

SELECT check_no AS "#", name AS check, violations, CASE WHEN violations = 0 THEN 'pass' ELSE 'FAIL' END AS result FROM checks ORDER BY check_no;
SELECT COUNT(*) AS checks, COUNT(*) FILTER (WHERE violations = 0) AS passed, COUNT(*) FILTER (WHERE violations <> 0 OR violations IS NULL) AS failed FROM checks;
