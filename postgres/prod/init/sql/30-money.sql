-- The money on each order: vouchers and coins, and with the delivery charge
-- the amount the buyer pays. As working tables.

-- Room for the joins over all orders; the sessions beside this one mostly sort.
SET work_mem = '192MB';

-- A coin is worth one hundredth of a US dollar, at the market's usual rate.
ALTER TABLE seed.markets ADD COLUMN coin_value NUMERIC;
UPDATE seed.markets SET coin_value = ROUND((0.01 / usd_rate)::NUMERIC, 4);

-- ----------------------------------------------------------------- vouchers
-- The platform issues, per market: four vouchers a month (two amounts off, two
-- percentages off, each for a small and a large basket), two more for every
-- double day, and two free-shipping vouchers a week. A shop that gives
-- vouchers issues one every two months. period_no is the month, campaign,
-- week or two-month block; tier tells the vouchers of a period apart.
CREATE UNLOGGED TABLE seed.vouchers AS
WITH platform AS (
  SELECT 'monthly' AS kind, d.market_code, x.month_no AS period_no, t.tier, t.voucher_type, t.value_usd, t.percent, t.cap_usd, t.min_usd,
         DATE_TRUNC('month', MIN(d.local_date)::TIMESTAMP) AT TIME ZONE d.timezone AS starts_at,
         (DATE_TRUNC('month', MIN(d.local_date)::TIMESTAMP) + INTERVAL '1 month') AT TIME ZONE d.timezone AS ends_at,
         d.market_code || UPPER(TO_CHAR(MIN(d.local_date), 'MONYY')) || '-' || t.code AS code
  FROM seed.calendar AS d
  CROSS JOIN LATERAL (SELECT EXTRACT(YEAR FROM d.local_date)::INT * 12 + d.mm AS month_no) AS x
  CROSS JOIN (VALUES (1, 'fixed_amount', 1.0, NULL::INT, NULL::NUMERIC, 8.0, 'SAVE1'), (2, 'fixed_amount', 3.0, NULL, NULL, 25.0, 'SAVE3'),
                     (3, 'percentage', NULL, 8, 2.0, 5.0, '8OFF'), (4, 'percentage', NULL, 12, 5.0, 20.0, '12OFF')) AS t(tier, voucher_type, value_usd, percent, cap_usd, min_usd, code)
  GROUP BY d.market_code, d.timezone, x.month_no, t.tier, t.voucher_type, t.value_usd, t.percent, t.cap_usd, t.min_usd, t.code
  UNION ALL
  SELECT 'campaign', k.market_code, k.campaign_id, t.tier, t.voucher_type, t.value_usd, t.percent, t.cap_usd, t.min_usd,
         k.starts_at, k.ends_at, k.market_code || TO_CHAR(k.campaign_key, 'MMDDYY') || '-' || t.code
  FROM seed.campaigns AS k
  CROSS JOIN (VALUES (1, 'fixed_amount', 2.0, NULL::INT, NULL::NUMERIC, 12.0, 'MEGA2'), (2, 'percentage', NULL, 15, 4.0, 10.0, 'MEGA15')) AS t(tier, voucher_type, value_usd, percent, cap_usd, min_usd, code)
  WHERE k.campaign_type = 'double_day'
  UNION ALL
  SELECT 'shipping', d.market_code, d.day_no / 7, t.tier, 'free_shipping', t.value_usd * m.ship_usd, NULL, NULL, t.min_usd,
         MIN(d.day_start), MAX(d.day_start) + INTERVAL '24 hours', d.market_code || 'SHIP' || TO_CHAR(MIN(d.local_date), 'MMDDYY') || '-' || t.tier
  FROM seed.calendar AS d JOIN seed.markets AS m USING (market_code)
  CROSS JOIN (VALUES (1, 1.0, 3.0), (2, 2.5, 12.0)) AS t(tier, value_usd, min_usd)
  WHERE d.day_no <= 371
  GROUP BY d.market_code, d.day_no / 7, t.tier, t.value_usd, m.ship_usd, t.min_usd
), drawn AS (
  SELECT p.kind, p.market_code, NULL::BIGINT AS shop_id, p.period_no, p.tier, p.voucher_type, p.value_usd, p.percent, p.cap_usd, p.min_usd, p.starts_at, p.ends_at, p.code,
         p.starts_at - INTERVAL '5 days' AS created_at
  FROM platform AS p
  UNION ALL
  -- A shop's voucher: an amount or a percentage off, worth about an eighth of the basket it asks for.
  SELECT 'shop', s.market_code, s.shop_id, b, 1, CASE WHEN seed.h(s.shop_id, b) < 0.6 THEN 'fixed_amount' ELSE 'percentage' END,
         0.5 + 2.5 * seed.h(s.shop_id, b + 100), 5 + FLOOR(10 * seed.h(s.shop_id, b + 100))::INT, 1 + 3 * seed.h(s.shop_id, b + 200), 4 + 20 * seed.h(s.shop_id, b + 100),
         GREATEST(MIN(d.day_start), s.active_from), MAX(d.day_start) + INTERVAL '24 hours', 'SHOP' || s.shop_id || '-' || CHR(65 + b),
         GREATEST(MIN(d.day_start), s.active_from) - INTERVAL '1 hour' * (1 + 47 * seed.h(s.shop_id, b + 300))
  FROM seed.shops AS s
  JOIN seed.calendar AS d ON d.market_code = s.market_code AND d.day_no <= 395
  CROSS JOIN LATERAL (SELECT d.day_no / 61 AS b) AS x
  WHERE s.has_vouchers
  GROUP BY s.market_code, s.shop_id, s.active_from, s.active_to, b
  HAVING MAX(d.day_start) > s.active_from AND MIN(d.day_start) < s.active_to
)
SELECT ROW_NUMBER() OVER (ORDER BY d.created_at, d.code) AS voucher_id, d.kind, d.market_code, d.shop_id, d.period_no, d.tier, d.code, d.voucher_type,
       CASE WHEN d.shop_id IS NULL THEN 'platform' ELSE 'shop' END AS issuer_type,
       CASE WHEN d.voucher_type = 'percentage' THEN d.percent ELSE seed.round_to(d.value_usd / m.usd_rate, m.unit) END::NUMERIC(14, 2) AS discount_value,
       CASE WHEN d.voucher_type = 'percentage' THEN seed.round_to(d.cap_usd / m.usd_rate, m.unit) END AS max_discount_amount,
       seed.round_to(d.min_usd / m.usd_rate, m.unit) AS min_spend, d.starts_at, d.ends_at, d.created_at
FROM drawn AS d JOIN seed.markets AS m USING (market_code);
ANALYZE seed.vouchers;

-- ------------------------------------------------------- vouchers on orders
-- The vouchers each order tries to use: its shop's, one of the platform's and
-- a free-shipping one. One order in four from a shop with vouchers tries the
-- shop's; one order in ten tries a platform voucher, one in three on a double
-- day, when there are special ones; and a third of those from a shop in the
-- free-shipping programme try that.
CREATE UNLOGGED TABLE seed.voucher_wants AS
SELECT o.order_id, o.user_id, o.shop_id, o.market_code, o.ordered_at, o.items_amount, o.shipping_fee, o.day_no, o.month_no,
       o.has_vouchers AND x.u_shop < 0.25 AS wants_shop,
       CASE WHEN d.is_double_day AND x.u_platform < 0.34 THEN d.campaign_id END AS wants_campaign,
       NOT d.is_double_day AND x.u_platform < 0.10 AS wants_monthly,
       o.in_free_shipping_programme AND x.u_shipping < 0.32 AS wants_shipping,
       FLOOR(x.u_tier * 2)::INT AS pick, o.items_amount::FLOAT8 * m.usd_rate AS usd
FROM seed.orders AS o
JOIN seed.markets AS m USING (market_code)
JOIN seed.days AS d USING (market_code, day_no)
CROSS JOIN LATERAL (SELECT RANDOM() AS u_shop, RANDOM() AS u_platform, RANDOM() AS u_tier, RANDOM() AS u_shipping WHERE o.order_id > 0) AS x;
ANALYZE seed.voucher_wants;

-- A voucher applies if the order reaches its minimum spend and falls in its
-- period. A user can use a voucher once, so of several orders that try the
-- same one, only the first gets it.
CREATE UNLOGGED TABLE seed.order_vouchers AS
WITH wanted AS (
  SELECT w.*, v.voucher_id, v.kind, v.issuer_type, v.voucher_type, v.discount_value, v.max_discount_amount, v.min_spend, v.starts_at, v.ends_at
  FROM seed.voucher_wants AS w JOIN seed.vouchers AS v ON v.kind = 'shop' AND v.shop_id = w.shop_id AND v.period_no = w.day_no / 61
  WHERE w.wants_shop
  UNION ALL
  SELECT w.*, v.voucher_id, v.kind, v.issuer_type, v.voucher_type, v.discount_value, v.max_discount_amount, v.min_spend, v.starts_at, v.ends_at
  FROM seed.voucher_wants AS w JOIN seed.vouchers AS v ON v.kind = 'campaign' AND v.market_code = w.market_code AND v.period_no = w.wants_campaign AND v.tier = 1 + w.pick
  UNION ALL
  -- The monthly vouchers for a large basket are tiers 2 and 4, those for a small one 1 and 3.
  SELECT w.*, v.voucher_id, v.kind, v.issuer_type, v.voucher_type, v.discount_value, v.max_discount_amount, v.min_spend, v.starts_at, v.ends_at
  FROM seed.voucher_wants AS w JOIN seed.vouchers AS v ON v.kind = 'monthly' AND v.market_code = w.market_code AND v.period_no = w.month_no
    AND v.tier = CASE WHEN w.usd >= 25 THEN 2 ELSE 1 END + 2 * w.pick
  WHERE w.wants_monthly
  UNION ALL
  SELECT w.*, v.voucher_id, v.kind, v.issuer_type, v.voucher_type, v.discount_value, v.max_discount_amount, v.min_spend, v.starts_at, v.ends_at
  FROM seed.voucher_wants AS w JOIN seed.vouchers AS v ON v.kind = 'shipping' AND v.market_code = w.market_code AND v.period_no = w.day_no / 7
    AND v.tier = CASE WHEN w.usd >= 12 THEN 2 ELSE 1 END
  WHERE w.wants_shipping
), first_use AS (
  SELECT w.*, ROW_NUMBER() OVER (PARTITION BY w.user_id, w.voucher_id ORDER BY w.ordered_at, w.order_id) AS use_no
  FROM wanted AS w
  WHERE w.items_amount >= w.min_spend AND w.ordered_at >= w.starts_at AND w.ordered_at < w.ends_at
)
SELECT ROW_NUMBER() OVER (ORDER BY f.ordered_at, f.order_id, f.voucher_id) AS order_voucher_id, f.order_id, f.voucher_id, f.user_id, f.kind, f.issuer_type AS funded_by, f.ordered_at,
       CASE f.voucher_type WHEN 'fixed_amount' THEN f.discount_value
                           WHEN 'percentage' THEN LEAST(f.max_discount_amount, ROUND(f.items_amount * f.discount_value / 100, 2))
                           ELSE LEAST(f.shipping_fee, f.discount_value) END AS discount_amount
FROM first_use AS f
WHERE f.use_no = 1;
ANALYZE seed.order_vouchers;

CREATE UNLOGGED TABLE seed.order_voucher_sums AS
SELECT order_id, COALESCE(SUM(discount_amount) FILTER (WHERE kind = 'shop'), 0) AS shop_voucher_amount,
       COALESCE(SUM(discount_amount) FILTER (WHERE kind IN ('monthly', 'campaign')), 0) AS platform_voucher_amount,
       COALESCE(SUM(discount_amount) FILTER (WHERE kind = 'shipping'), 0) AS shipping_discount_amount
FROM seed.order_vouchers GROUP BY order_id;
ANALYZE seed.order_voucher_sums;

-- -------------------------------------------------------------------- coins
-- Coins are earned on completed orders from shops in the cashback programme
-- (2% of the goods) and by checking in to the app. A user may spend, on any
-- one order, four fifths of what they earned since they last spent, which
-- keeps the balance from ever going below zero.
CREATE UNLOGGED TABLE seed.coin_events AS
WITH earned AS (
  SELECT o.user_id, 'earned_order' AS transaction_type, o.completed_at AS created_at, o.order_id,
         GREATEST(1, LEAST(500, FLOOR(o.items_amount * 0.02 / m.coin_value)))::INT AS coins
  FROM seed.orders AS o JOIN seed.markets AS m USING (market_code)
  WHERE o.status = 'completed' AND o.in_cashback_programme
  UNION ALL
  -- One user in eighty checks in, on anything from three to sixty days.
  SELECT u.user_id, 'earned_check_in', x.created_at, NULL, 1 + FLOOR(RANDOM() * RANDOM() * 5)::INT
  FROM seed.users AS u CROSS JOIN seed.params AS p
  CROSS JOIN LATERAL GENERATE_SERIES(1, 3 + FLOOR(60 * POWER(seed.h(u.user_id, 78), 2))::INT) AS g
  CROSS JOIN LATERAL (SELECT GREATEST(u.created_at, p.year_start) + (p.seeded_at - GREATEST(u.created_at, p.year_start)) * RANDOM() AS created_at WHERE g > 0) AS x
  WHERE seed.h(u.user_id, 77) < 0.0125
), spending AS (
  -- Orders on which the buyer wants to use coins: one in seven.
  SELECT o.user_id, o.order_id, o.ordered_at, o.cancelled_at, m.coin_value,
         o.items_amount - COALESCE(v.shop_voucher_amount, 0) - COALESCE(v.platform_voucher_amount, 0) AS to_pay
  FROM seed.orders AS o JOIN seed.markets AS m USING (market_code) LEFT JOIN seed.order_voucher_sums AS v USING (order_id)
  WHERE seed.h(o.order_id, 21) < 0.14
), balances AS (
  SELECT e.*, SUM(e.coins) OVER (PARTITION BY e.user_id ORDER BY e.created_at, e.is_spend) AS earned_so_far
  FROM (
    SELECT user_id, created_at, coins, FALSE AS is_spend, NULL::BIGINT AS order_id, NULL::NUMERIC AS to_pay, NULL::NUMERIC AS coin_value, NULL::TIMESTAMPTZ AS cancelled_at FROM earned
    UNION ALL
    SELECT user_id, ordered_at, 0, TRUE, order_id, to_pay, coin_value, cancelled_at FROM spending
  ) AS e
), spent AS (
  SELECT b.user_id, b.order_id, b.created_at, b.cancelled_at,
         -- At most a quarter of what is left to pay for the goods.
         LEAST(FLOOR(0.8 * (b.earned_so_far - COALESCE(LAG(b.earned_so_far) OVER (PARTITION BY b.user_id ORDER BY b.created_at), 0))),
               FLOOR(b.to_pay * 0.25 / b.coin_value))::INT AS coins
  FROM balances AS b
  WHERE b.is_spend
)
SELECT user_id, transaction_type, coins, order_id, created_at FROM earned
UNION ALL
SELECT user_id, 'spent_order', -coins, order_id, created_at FROM spent WHERE coins > 0
UNION ALL
-- A cancelled order gives the coins back.
SELECT user_id, 'refunded', coins, order_id, cancelled_at FROM spent WHERE coins > 0 AND cancelled_at IS NOT NULL;
ANALYZE seed.coin_events;

-- ------------------------------------------------------- the order's amounts
CREATE UNLOGGED TABLE seed.order_money AS
SELECT o.order_id, o.checkout_id, o.items_amount, COALESCE(v.shop_voucher_amount, 0) AS shop_voucher_amount, COALESCE(v.platform_voucher_amount, 0) AS platform_voucher_amount,
       COALESCE(c.coins, 0) AS coins_spent, COALESCE(ROUND(c.coins * m.coin_value, 2), 0) AS coins_redeemed_amount,
       o.shipping_fee, COALESCE(v.shipping_discount_amount, 0) AS shipping_discount_amount, o.shipping_cost, o.measured_grams,
       o.items_amount - COALESCE(v.shop_voucher_amount, 0) - COALESCE(v.platform_voucher_amount, 0) - COALESCE(ROUND(c.coins * m.coin_value, 2), 0)
         + o.shipping_fee - COALESCE(v.shipping_discount_amount, 0) AS total_amount
FROM seed.orders AS o
JOIN seed.markets AS m USING (market_code)
LEFT JOIN seed.order_voucher_sums AS v USING (order_id)
LEFT JOIN (SELECT order_id, -coins AS coins FROM seed.coin_events WHERE transaction_type = 'spent_order') AS c USING (order_id);
ANALYZE seed.order_money;

-- What the buyer owes for a whole checkout, and how many orders it became.
CREATE UNLOGGED TABLE seed.checkout_totals AS
SELECT checkout_id, SUM(total_amount) AS total_amount, COUNT(*) AS order_count FROM seed.order_money GROUP BY checkout_id;
ANALYZE seed.checkout_totals;

-- What a refunded return gives back. To the buyer: what they paid for the
-- returned goods, or everything when the whole order goes back. Off the
-- seller's settlement: the value of the goods after the shop's own voucher.
CREATE UNLOGGED TABLE seed.return_money AS
SELECT r.return_id, r.order_id, r.is_full, x.returned_value,
       CASE WHEN r.is_full THEN m.total_amount
            ELSE ROUND(x.returned_value * (m.items_amount - m.shop_voucher_amount - m.platform_voucher_amount - m.coins_redeemed_amount) / m.items_amount, 2) END AS buyer_refund,
       ROUND(x.returned_value * (m.items_amount - m.shop_voucher_amount) / m.items_amount, 2) AS seller_refund
FROM seed.returns AS r
JOIN seed.order_money AS m USING (order_id)
JOIN (SELECT return_id, SUM(quantity * unit_price) AS returned_value FROM seed.return_items GROUP BY return_id) AS x USING (return_id)
WHERE r.status = 'refunded';
ANALYZE seed.return_money;
