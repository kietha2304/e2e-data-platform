-- Orders, order lines and returns, as working tables in the seed schema.
-- The sessions that follow (2x-*.sql) each load a few target tables from them.

-- ---------------------------------------------------------------- orders
-- One row per order with everything decided about it: who, where from, which
-- carrier, and when each step of its life happened. A step that would fall
-- after "now" has not happened yet, which is what leaves recent orders
-- pending, paid or in transit.
CREATE UNLOGGED TABLE seed.orders AS
WITH placed AS (
  SELECT ROW_NUMBER() OVER (ORDER BY ordered_at) AS order_id, *
  FROM (
    SELECT d.day_no, d.n_customers_so_far, d.promotion_ids,
           -- Few orders at night, most in the evening.
           d.day_start + INTERVAL '1 second' * (86400 * d.day_fraction *
             CASE WHEN r.u_time < 0.06 THEN r.u_time / 0.06 * 0.29
                  WHEN r.u_time < 0.36 THEN 0.29 + (r.u_time - 0.06) / 0.30 * 0.21
                  WHEN r.u_time < 0.66 THEN 0.50 + (r.u_time - 0.36) / 0.30 * 0.25
                  ELSE 0.75 + (r.u_time - 0.66) / 0.34 * 0.25 END) AS ordered_at,
           r.*
    FROM seed.days AS d
    CROSS JOIN LATERAL (
      SELECT RANDOM() AS u_time, RANDOM() AS u_who, RANDOM() AS u_customer, RANDOM() AS u_loyal,
             RANDOM() AS u_promo, RANDOM() AS u_promo_pick, RANDOM() AS u_channel, RANDOM() AS u_items,
             RANDOM() AS u_cancel, RANDOM() AS u_unpaid, RANDOM() AS u_pay, RANDOM() AS u_handle,
             RANDOM() AS u_transit, RANDOM() AS u_late, RANDOM() AS u_carrier, RANDOM() AS u_address,
             RANDOM() AS u_return, RANDOM() AS u_lost, RANDOM() AS u_method, RANDOM() AS u_fail,
             RANDOM() AS u_split, RANDOM() AS u_ticket, RANDOM() AS u_goodwill
      FROM GENERATE_SERIES(1, d.n_orders)
    ) AS r
  ) AS draws
), shaped AS (
  SELECT p.*,
         -- About a fifth of orders come from people who signed up recently, half
         -- from a loyal 15% of customers (ids 1, 2 and 3 of every 20), the rest
         -- from anyone. That gives many one-time buyers and a few heavy ones.
         LEAST(p.n_customers_so_far, GREATEST(1, CASE
           WHEN p.u_who < 0.22 THEN p.n_customers_so_far - FLOOR(p.u_customer * 0.03 * p.n_customers_so_far)::BIGINT
           WHEN p.u_who < 0.70 THEN (FLOOR(p.u_customer * p.n_customers_so_far)::BIGINT / 20) * 20 + 1 + FLOOR(p.u_loyal * 3)::INT
           ELSE 1 + FLOOR(p.u_customer * p.n_customers_so_far)::BIGINT END)) AS customer_id,
         -- The code the customer enters. Whether it applies depends on the order's size.
         CASE WHEN p.u_promo < 0.22 AND p.promotion_ids IS NOT NULL
              THEN p.promotion_ids[1 + FLOOR(p.u_promo_pick * CARDINALITY(p.promotion_ids))::INT] END AS offered_promotion_id,
         CASE WHEN p.u_channel < 0.55 THEN 'web' WHEN p.u_channel < 0.90 THEN 'mobile_app' ELSE 'marketplace' END AS channel,
         CASE WHEN p.u_items < 0.34 THEN 1 WHEN p.u_items < 0.61 THEN 2 WHEN p.u_items < 0.79 THEN 3
              WHEN p.u_items < 0.90 THEN 4 WHEN p.u_items < 0.96 THEN 5 ELSE 6 END AS n_items
  FROM placed AS p
), routed AS (
  SELECT s.*, c.country_code, k.tax_rate, k.warehouse_id,
         -- 14% pay for express and 5% choose economy; the rest go with one of
         -- the two standard carriers of their warehouse.
         CASE WHEN s.u_carrier < 0.14 THEN 7
              WHEN s.u_carrier < 0.19 THEN 8
              WHEN k.warehouse_id = 1 THEN CASE WHEN s.u_carrier < 0.62 THEN 1 ELSE 2 END
              WHEN k.warehouse_id = 2 THEN CASE WHEN s.u_carrier < 0.85 THEN 3 ELSE 4 END
              WHEN k.warehouse_id = 3 THEN CASE WHEN s.u_carrier < 0.85 THEN 4 ELSE 3 END
              ELSE CASE WHEN s.u_carrier < 0.60 THEN 5 ELSE 6 END END AS carrier_id
  FROM shaped AS s
  JOIN customers AS c ON c.customer_id = s.customer_id
  JOIN seed.countries AS k ON k.country_code = c.country_code
), timed AS (
  SELECT r.*, cr.delivery_days, cr.service_level, p.seeded_at,
         r.ordered_at + INTERVAL '1 minute' * (1 + 29 * r.u_pay * r.u_pay) AS paid_raw,
         INTERVAL '1 day' * (0.3 + 2.2 * POWER(r.u_handle, 1.5)) AS handling,
         -- Usually inside the carrier's promise; 9% of parcels run one to four days over.
         INTERVAL '1 day' * (cr.delivery_days * (0.55 + 0.4 * r.u_transit)
                             + CASE WHEN r.u_late < 0.09 THEN 1 + 3 * r.u_transit ELSE 0 END) AS transit,
         -- 2% are cancelled before they are paid, 2% after payment and before shipping.
         CASE WHEN r.u_cancel < 0.02 THEN 'before_payment' WHEN r.u_cancel < 0.04 THEN 'after_payment' END AS cancel_kind
  FROM routed AS r
  JOIN carriers AS cr USING (carrier_id)
  CROSS JOIN seed.params AS p
), cancelled AS (
  SELECT t.*,
         CASE WHEN c.cancelled_raw <= t.seeded_at THEN c.cancelled_raw END AS cancelled_at
  FROM timed AS t
  CROSS JOIN LATERAL (
    SELECT CASE t.cancel_kind WHEN 'before_payment' THEN t.ordered_at + INTERVAL '1 hour' * (0.2 + 40 * t.u_handle)
                              WHEN 'after_payment' THEN t.paid_raw + t.handling * t.u_transit END AS cancelled_raw
  ) AS c
), paid AS (
  SELECT c.*,
         CASE WHEN c.cancel_kind = 'before_payment' THEN NULL
              -- A few recent orders are still waiting for a payment that will not come.
              WHEN c.u_unpaid < 0.02 AND c.ordered_at > c.seeded_at - INTERVAL '3 days' THEN NULL
              WHEN c.paid_raw <= c.seeded_at THEN c.paid_raw END AS paid_at
  FROM cancelled AS c
), shipped AS (
  SELECT p.*,
         CASE WHEN p.paid_at IS NULL OR p.cancelled_at IS NOT NULL THEN NULL
              WHEN p.paid_raw + p.handling <= p.seeded_at THEN p.paid_raw + p.handling END AS shipped_at
  FROM paid AS p
), delivered AS (
  SELECT s.*,
         s.shipped_at IS NOT NULL AND s.u_lost < 0.003 AS is_lost,
         CASE WHEN s.shipped_at IS NULL OR s.u_lost < 0.003 THEN NULL
              WHEN s.shipped_at + s.transit <= s.seeded_at THEN s.shipped_at + s.transit END AS delivered_at,
         -- Promised at payment: two days to pack plus the carrier's delivery days.
         (s.paid_at + INTERVAL '2 days' + s.delivery_days * INTERVAL '1 day')::DATE AS promised_date
  FROM shipped AS s
)
SELECT d.order_id, d.customer_id,
       -- Three customers in ten have a second address (see 26-service.sql) and
       -- send a third of their orders there.
       CASE WHEN d.customer_id % 10 < 3 AND d.u_address < 0.35
            THEN t.n_customers + (d.customer_id / 10) * 3 + d.customer_id % 10 + 1
            ELSE d.customer_id END AS shipping_address_id,
       d.country_code, d.tax_rate, d.offered_promotion_id, d.channel, d.n_items,
       d.warehouse_id, d.carrier_id, d.delivery_days, d.service_level,
       d.ordered_at, d.paid_at, d.shipped_at, d.delivered_at, d.cancelled_at,
       CASE WHEN d.cancelled_at IS NOT NULL THEN 'cancelled'
            WHEN d.delivered_at IS NOT NULL THEN 'delivered'
            WHEN d.shipped_at IS NOT NULL THEN 'shipped'
            WHEN d.paid_at IS NOT NULL THEN 'paid'
            ELSE 'pending' END AS status,
       d.promised_date, d.is_lost,
       COALESCE(d.delivered_at::DATE > d.promised_date, FALSE) AS is_late,
       d.u_method, d.u_fail, d.u_split, d.u_return, d.u_ticket, d.u_goodwill
FROM delivered AS d CROSS JOIN seed.totals AS t
ORDER BY d.order_id;

-- A customer cannot order before signing up. Sign-up and order times were
-- drawn separately, so the few first orders that fall earlier on the sign-up
-- day pull the sign-up back to just before them.
UPDATE customers AS c
SET created_at = f.first_ordered_at - INTERVAL '1 minute' * (2 + 20 * RANDOM())
FROM (SELECT customer_id, MIN(ordered_at) AS first_ordered_at FROM seed.orders GROUP BY customer_id) AS f
WHERE f.customer_id = c.customer_id AND c.created_at > f.first_ordered_at;

-- ------------------------------------------------------------ order lines
-- Popular products are ordered far more often than the rest: a tenth of the
-- catalogue takes about a third of the lines. Multiplying the rank by a prime
-- spreads the popular products across the id range.
CREATE UNLOGGED TABLE seed.items AS
WITH lines AS (
  SELECT o.order_id, o.ordered_at, o.offered_promotion_id, l.line_no,
         1 + ((1 + FLOOR(p.n_products * POWER(RANDOM(), 2.2))::BIGINT) * 7919) % p.n_products AS product_id,
         RANDOM() AS u_quantity
  FROM seed.orders AS o
  CROSS JOIN seed.params AS p
  CROSS JOIN LATERAL GENERATE_SERIES(1, o.n_items) AS l(line_no)
), distinct_lines AS (
  -- A product appears once per order.
  SELECT DISTINCT ON (order_id, product_id) *
  FROM lines
  ORDER BY order_id, product_id, line_no
), priced AS (
  SELECT d.order_id, d.ordered_at, d.offered_promotion_id, d.line_no, d.product_id, x.quantity, pr.unit_price,
         x.quantity * pr.unit_price AS line_amount,
         SUM(x.quantity * pr.unit_price) OVER (PARTITION BY d.order_id) AS order_subtotal
  FROM distinct_lines AS d
  JOIN products AS pr USING (product_id)
  CROSS JOIN LATERAL (
    SELECT CASE WHEN d.u_quantity < 0.80 THEN 1 WHEN d.u_quantity < 0.95 THEN 2 WHEN d.u_quantity < 0.99 THEN 3 ELSE 4 END AS quantity
  ) AS x
)
SELECT ROW_NUMBER() OVER (ORDER BY i.order_id, i.line_no) AS order_item_id,
       i.order_id, i.line_no, i.ordered_at, i.product_id, i.quantity, i.unit_price, i.line_amount,
       -- The promotion counts only if the order reaches its minimum amount.
       CASE WHEN i.order_subtotal >= pm.min_order_amount THEN pm.promotion_id END AS promotion_id,
       CASE WHEN i.order_subtotal >= pm.min_order_amount AND pm.discount_type = 'percent'
              THEN ROUND(i.line_amount * pm.discount_value / 100, 2)
            WHEN i.order_subtotal >= pm.min_order_amount AND pm.discount_type = 'fixed_amount'
              THEN ROUND(pm.discount_value * i.line_amount / i.order_subtotal, 2)
            ELSE 0 END AS discount_amount
FROM priced AS i
LEFT JOIN promotions AS pm ON pm.promotion_id = i.offered_promotion_id
ORDER BY i.order_id, i.line_no;

-- The money on each order, from its lines.
CREATE UNLOGGED TABLE seed.order_money AS
SELECT o.order_id, t.promotion_id, t.units, t.subtotal, t.discount, x.shipping, x.tax,
       t.subtotal - t.discount + x.shipping + x.tax AS total
FROM seed.orders AS o
JOIN (
  SELECT order_id, MAX(promotion_id) AS promotion_id, SUM(quantity) AS units,
         SUM(line_amount) AS subtotal, SUM(discount_amount) AS discount
  FROM seed.items
  GROUP BY order_id
) AS t USING (order_id)
LEFT JOIN promotions AS pm ON pm.promotion_id = t.promotion_id
CROSS JOIN LATERAL (
  SELECT -- Shipping is free with a free-shipping code or from $75 of goods.
         CASE WHEN pm.discount_type = 'free_shipping' OR t.subtotal - t.discount >= 75 THEN 0
              ELSE CASE o.service_level WHEN 'express' THEN 12.99 WHEN 'economy' THEN 3.99 ELSE 5.99 END
         END::NUMERIC(12, 2) AS shipping,
         ROUND((t.subtotal - t.discount) * o.tax_rate, 2) AS tax
) AS x
ORDER BY o.order_id;

-- ---------------------------------------------------------------- returns
-- About 8.5% of delivered orders have goods sent back, within three weeks of
-- delivery. Late deliveries are often returned for that reason.
CREATE UNLOGGED TABLE seed.returns AS
WITH requested AS (
  SELECT o.order_id, o.is_late, p.seeded_at,
         o.delivered_at + INTERVAL '1 day' * (0.5 + 20 * POWER(RANDOM(), 2)) AS requested_at,
         RANDOM() AS u_reason, RANDOM() AS u_rejected, RANDOM() AS u_approve, RANDOM() AS u_receive, RANDOM() AS u_refund
  FROM seed.orders AS o CROSS JOIN seed.params AS p
  WHERE o.delivered_at IS NOT NULL AND o.u_return < 0.085
), stepped AS (
  SELECT r.*,
         r.u_rejected < 0.06 AS is_rejected,
         r.requested_at + INTERVAL '1 day' * (0.2 + 1.3 * r.u_approve) AS decided_raw,
         r.requested_at + INTERVAL '1 day' * (0.2 + 1.3 * r.u_approve) + INTERVAL '1 day' * (2 + 6 * r.u_receive) AS received_raw,
         r.requested_at + INTERVAL '1 day' * (0.2 + 1.3 * r.u_approve) + INTERVAL '1 day' * (2 + 6 * r.u_receive)
           + INTERVAL '1 day' * (0.5 + 2.5 * r.u_refund) AS refunded_raw
  FROM requested AS r
  WHERE r.requested_at <= r.seeded_at
)
SELECT ROW_NUMBER() OVER (ORDER BY requested_at) AS return_id, order_id, requested_at,
       CASE WHEN is_late AND u_reason < 0.40 THEN 'arrived_late'
            WHEN u_reason < 0.42 THEN 'changed_mind' WHEN u_reason < 0.68 THEN 'not_as_described'
            WHEN u_reason < 0.84 THEN 'damaged' WHEN u_reason < 0.95 THEN 'wrong_item' ELSE 'arrived_late' END AS reason,
       CASE WHEN decided_raw > seeded_at THEN 'requested'
            WHEN is_rejected THEN 'rejected'
            WHEN received_raw > seeded_at THEN 'approved'
            WHEN refunded_raw > seeded_at THEN 'received'
            ELSE 'refunded' END AS status,
       CASE WHEN NOT is_rejected AND received_raw <= seeded_at THEN received_raw END AS received_at,
       CASE WHEN NOT is_rejected AND refunded_raw <= seeded_at THEN refunded_raw END AS refunded_at,
       LEAST(seeded_at, CASE WHEN is_rejected THEN decided_raw ELSE refunded_raw END) AS updated_at
FROM stepped
ORDER BY requested_at;

-- The first line of the order always comes back, each other line one time in three.
CREATE UNLOGGED TABLE seed.return_items AS
SELECT ROW_NUMBER() OVER (ORDER BY r.return_id, i.order_item_id) AS return_item_id,
       r.return_id, r.order_id, i.order_item_id, i.product_id, x.quantity,
       CASE WHEN r.reason = 'damaged' AND x.u_condition < 0.85 THEN 'damaged'
            WHEN x.u_condition < 0.55 THEN 'new' WHEN x.u_condition < 0.95 THEN 'opened' ELSE 'damaged' END AS condition,
       r.requested_at,
       -- What the customer gets back for the line: the goods net of discount, plus tax.
       ROUND(x.quantity * (i.line_amount - i.discount_amount) / i.quantity * (1 + o.tax_rate), 2) AS refund_amount
FROM seed.returns AS r
JOIN seed.items AS i USING (order_id)
JOIN seed.orders AS o USING (order_id)
CROSS JOIN LATERAL (SELECT 1 + FLOOR(RANDOM() * i.quantity)::INT AS quantity, RANDOM() AS u_condition, RANDOM() AS u_keep) AS x
WHERE i.line_no = 1 OR x.u_keep < 0.35
ORDER BY r.return_id, i.order_item_id;
