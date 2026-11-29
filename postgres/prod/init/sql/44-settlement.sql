-- order_settlements, shop_wallet_transactions and shop_withdrawals.

SET work_mem = '128MB';

-- The settlement of every completed order. Commission is charged line by
-- line, at the rate for the market, the product's top-level category and the
-- kind of shop on the day of the order (15-orders.sql looked it up), on what
-- is left of the line after returns and the shop's own voucher. The service fee is 3% for the
-- free-shipping programme and 2% for the cashback programme. The transaction
-- fee is the payment method's rate on what the buyer paid and kept.
CREATE UNLOGGED TABLE seed.settlements AS
SELECT ROW_NUMBER() OVER (ORDER BY o.completed_at, o.order_id) AS settlement_id, o.order_id, o.shop_id, o.market_code, o.completed_at,
       y.items_amount, y.shop_voucher_amount, x.refund_amount, x.commission_fee, x.service_fee, x.transaction_fee,
       y.shipping_fee - y.shipping_discount_amount AS shipping_fee_paid_by_buyer, y.shipping_discount_amount AS shipping_rebate_from_platform, y.shipping_cost AS actual_shipping_cost,
       y.items_amount - y.shop_voucher_amount - x.refund_amount - x.commission_fee - x.service_fee - x.transaction_fee
         + y.shipping_fee - y.shipping_cost AS escrow_amount
FROM seed.orders AS o
JOIN seed.order_money AS y USING (order_id)
JOIN seed.order_goods AS g USING (order_id)
-- The commission that falls away with the units a refunded return gave back.
LEFT JOIN (SELECT ri.order_id, SUM(ri.commission_rate * ri.unit_price * ri.quantity) AS returned_commission_goods
           FROM seed.return_items AS ri JOIN seed.return_money AS y USING (return_id) GROUP BY ri.order_id) AS rg USING (order_id)
LEFT JOIN seed.return_money AS rm USING (order_id)
CROSS JOIN LATERAL (
  SELECT COALESCE(rm.seller_refund, 0) AS refund_amount,
         ROUND((g.order_commission_goods - COALESCE(rg.returned_commission_goods, 0)) * (y.items_amount - y.shop_voucher_amount) / y.items_amount, 2) AS commission_fee,
         ROUND((CASE WHEN o.in_free_shipping_programme THEN 0.03 ELSE 0 END + CASE WHEN o.in_cashback_programme THEN 0.02 ELSE 0 END)
               * (y.items_amount - y.shop_voucher_amount - COALESCE(rm.seller_refund, 0)), 2) AS service_fee,
         ROUND(o.fee_rate * (y.total_amount - COALESCE(rm.buyer_refund, 0)), 2) AS transaction_fee
) AS x
WHERE o.status = 'completed';
ANALYZE seed.settlements;

INSERT INTO order_settlements (settlement_id, order_id, shop_id, currency_code, items_amount, shop_voucher_amount, refund_amount, commission_fee, service_fee,
                               transaction_fee, shipping_fee_paid_by_buyer, shipping_rebate_from_platform, actual_shipping_cost, escrow_amount, released_at, created_at)
SELECT s.settlement_id, s.order_id, s.shop_id, m.currency_code, s.items_amount, s.shop_voucher_amount, s.refund_amount, s.commission_fee, s.service_fee,
       s.transaction_fee, s.shipping_fee_paid_by_buyer, s.shipping_rebate_from_platform, s.actual_shipping_cost, s.escrow_amount, s.completed_at, s.completed_at
FROM seed.settlements AS s JOIN seed.markets AS m USING (market_code)
ORDER BY s.settlement_id;

-- ------------------------------------------------------------------ wallet
-- How each shop is paid out: 85% every week on their own weekday, 12% every
-- four weeks, and 3% have never withdrawn. A payout empties the wallet.
CREATE UNLOGGED TABLE seed.payout_plans AS
SELECT s.shop_id, s.market_code, CASE WHEN s.u_payout < 0.85 THEN 7 WHEN s.u_payout < 0.97 THEN 28 END AS payout_days,
       p.year_start - INTERVAL '28 days' + INTERVAL '1 hour' * 168 * seed.h(s.shop_id, 91) AS anchor
FROM seed.shops AS s CROSS JOIN seed.params AS p;

-- Everything that moves a wallet between payouts: income from settled orders,
-- and ad credit bought from the wallet. A lot of ad credit is paid from the
-- wallet only if it costs at most half of what has come in since the last
-- payout, and only once between two payouts; otherwise the seller pays by bank.
CREATE UNLOGGED TABLE seed.wallet_events AS
WITH events AS (
  SELECT s.shop_id, 'order_income' AS transaction_type, s.escrow_amount AS amount, s.order_id, s.completed_at AS created_at FROM seed.settlements AS s
  UNION ALL
  SELECT t.shop_id, 'ad_top_up', -t.amount, NULL, t.created_at FROM seed.ad_topups AS t
), placed AS (
  SELECT e.*, pp.payout_days, pp.anchor,
         CASE WHEN pp.payout_days IS NOT NULL THEN FLOOR(EXTRACT(EPOCH FROM e.created_at - pp.anchor) / (pp.payout_days * 86400))::INT ELSE 0 END AS period_no
  FROM events AS e JOIN seed.payout_plans AS pp USING (shop_id)
), summed AS (
  SELECT pl.*, SUM(CASE WHEN pl.transaction_type = 'order_income' THEN pl.amount ELSE 0 END) OVER (PARTITION BY pl.shop_id, pl.period_no ORDER BY pl.created_at, pl.transaction_type DESC) AS income_so_far
  FROM placed AS pl
), chosen AS (
  SELECT s.*, ROW_NUMBER() OVER (PARTITION BY s.shop_id, s.period_no, s.transaction_type ORDER BY s.created_at) AS position
  FROM summed AS s
  WHERE s.transaction_type = 'order_income' OR -s.amount <= 0.5 * s.income_so_far
)
SELECT shop_id, transaction_type, amount, order_id, created_at, payout_days, anchor, period_no
FROM chosen WHERE transaction_type = 'order_income' OR position = 1;
ANALYZE seed.wallet_events;

-- The payout at the end of each period that has ended: all that is in the
-- wallet. One in a hundred fails at the bank a day or two later; the money
-- comes back as an adjustment and is sent again within the hour.
CREATE UNLOGGED TABLE seed.withdrawals AS
WITH payouts AS (
  SELECT e.shop_id, e.period_no, SUM(e.amount) AS amount,
         e.anchor + INTERVAL '1 hour' * 24 * e.payout_days * (e.period_no + 1) AS requested_at
  FROM seed.wallet_events AS e
  WHERE e.payout_days IS NOT NULL
  GROUP BY e.shop_id, e.period_no, e.anchor, e.payout_days
  HAVING SUM(e.amount) > 0
), timed AS (
  SELECT po.*, po.requested_at + INTERVAL '1 hour' * (4 + 44 * seed.h(po.shop_id, po.period_no)) AS done_at, seed.h(po.shop_id, po.period_no + 5000) < 0.01 AS fails, p.seeded_at
  FROM payouts AS po CROSS JOIN seed.params AS p
  WHERE po.requested_at <= p.seeded_at
)
SELECT ROW_NUMBER() OVER (ORDER BY w.requested_at, w.shop_id) AS withdrawal_id, w.*
FROM (
  SELECT shop_id, amount, requested_at, CASE WHEN done_at > seeded_at THEN 'processing' WHEN fails THEN 'failed' ELSE 'completed' END AS status,
         CASE WHEN done_at <= seeded_at AND NOT fails THEN done_at END AS completed_at, LEAST(done_at, seeded_at) AS updated_at,
         CASE WHEN done_at <= seeded_at AND fails THEN done_at END AS failed_at
  FROM timed
  UNION ALL
  -- The second try of a failed payout.
  SELECT shop_id, amount, done_at + INTERVAL '1 minute' * (5 + 50 * seed.h(shop_id, period_no + 6000)),
         CASE WHEN done_at + INTERVAL '26 hours' > seeded_at THEN 'processing' ELSE 'completed' END,
         CASE WHEN done_at + INTERVAL '26 hours' <= seeded_at THEN done_at + INTERVAL '26 hours' END,
         LEAST(done_at + INTERVAL '26 hours', seeded_at), NULL
  FROM timed WHERE fails AND done_at + INTERVAL '1 hour' <= seeded_at
) AS w;

INSERT INTO shop_withdrawals (withdrawal_id, shop_id, amount, bank_name, status, requested_at, completed_at, updated_at)
SELECT w.withdrawal_id, w.shop_id, w.amount, b.banks[1 + FLOOR(seed.h(w.shop_id, 92) * CARDINALITY(b.banks))::INT], w.status, w.requested_at, w.completed_at, w.updated_at
FROM seed.withdrawals AS w
JOIN seed.shops AS s USING (shop_id)
JOIN (VALUES ('ID', ARRAY['Bank Central Asia', 'Bank Mandiri', 'Bank Rakyat Indonesia', 'Bank Negara Indonesia']),
             ('VN', ARRAY['Vietcombank', 'Techcombank', 'BIDV', 'VietinBank', 'MB Bank']),
             ('TH', ARRAY['Kasikornbank', 'Siam Commercial Bank', 'Bangkok Bank', 'Krungthai Bank']),
             ('PH', ARRAY['BDO Unibank', 'Bank of the Philippine Islands', 'Metrobank', 'UnionBank']),
             ('MY', ARRAY['Maybank', 'CIMB Bank', 'Public Bank', 'RHB Bank']),
             ('SG', ARRAY['DBS Bank', 'OCBC Bank', 'United Overseas Bank'])) AS b(market_code, banks) USING (market_code)
ORDER BY w.withdrawal_id;

INSERT INTO shop_wallet_transactions (wallet_transaction_id, shop_id, transaction_type, amount, order_id, withdrawal_id, created_at)
SELECT ROW_NUMBER() OVER (ORDER BY t.created_at, t.shop_id, t.sort_key), t.shop_id, t.transaction_type, t.amount, t.order_id, t.withdrawal_id, t.created_at
FROM (
  SELECT shop_id, transaction_type, amount, order_id, NULL::BIGINT AS withdrawal_id, created_at, 1 AS sort_key FROM seed.wallet_events
  UNION ALL
  SELECT shop_id, 'withdrawal', -amount, NULL, withdrawal_id, requested_at, 3 FROM seed.withdrawals
  UNION ALL
  SELECT shop_id, 'adjustment', amount, NULL, NULL, failed_at, 2 FROM seed.withdrawals WHERE failed_at IS NOT NULL
) AS t;
