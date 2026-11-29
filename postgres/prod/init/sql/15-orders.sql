-- Checkouts, orders and order lines as they were placed: who bought what from
-- which shop, when, and at what price. What became of each order afterwards
-- is decided in 20-lifecycle.sql.

-- This session runs alone, so its sorts of a million rows and more can stay in memory.
SET work_mem = '400MB';

-- ---------------------------------------------------------------- checkouts
-- One payment covers all of a checkout's orders, so whether and when a prepaid
-- checkout was paid is decided here, once: never_paid, paid_raw, and
-- expires_raw, the moment the system cancels its orders if it is not.
CREATE UNLOGGED TABLE seed.checkouts AS
SELECT ROW_NUMBER() OVER (ORDER BY x.ordered_at, x.user_id) AS checkout_id, x.*, ps.payment_method_id, ps.method_type, ps.fee_rate,
       -- Bank transfers are abandoned most often: the buyer has to leave the app to pay.
       NOT x.is_cod AND x.u_paid < CASE ps.method_type WHEN 'bank_transfer' THEN 0.045 WHEN 'e_wallet' THEN 0.016 WHEN 'card' THEN 0.016 ELSE 0.012 END AS never_paid,
       x.ordered_at + CASE WHEN ps.method_type = 'bank_transfer' THEN INTERVAL '1 second' * (120 + 21600 * POWER(x.u_pay_delay, 3))
                           ELSE INTERVAL '1 second' * (15 + 480 * x.u_pay_delay * x.u_pay_delay) END AS paid_raw,
       -- An unpaid order is cancelled after one, two or three days, depending on the payment method.
       x.ordered_at + INTERVAL '24 hours' * (1 + ps.payment_method_id % 3) AS expires_raw
FROM (
  SELECT r.market_code, r.day_no, r.campaign_id, r.enrolled_share, r.month_no, r.ordered_at, r.user_id, r.n_selling,
         CASE WHEN r.u_platform < r.ios_share THEN 'ios' WHEN r.u_platform < r.ios_share + 0.13 THEN 'web' ELSE 'android' END AS platform,
         -- Most buyers either always or never pay on delivery; the rest decide each time.
         CASE WHEN r.u_cod_mode < 0.7 THEN seed.h(r.user_id) < r.cod_share ELSE r.u_cod < r.cod_share END AS is_cod,
         CASE WHEN r.u_orders < 0.77 THEN 1 WHEN r.u_orders < 0.93 THEN 2 WHEN r.u_orders < 0.98 THEN 3 ELSE 4 END AS n_orders,
         r.u_method, r.u_cart < 0.72 AS from_cart, r.u_address, r.u_paid, r.u_pay_delay, r.u_fail
  FROM (
    SELECT d.market_code, d.day_no, d.campaign_id, d.enrolled_share, d.month_no, m.ios_share, m.cod_share, n.n_selling, u.*,
           -- Evenings are busier than mornings; a double day opens with a rush at midnight.
           d.day_start + INTERVAL '1 second' * (86400 * d.day_fraction *
             CASE WHEN d.is_double_day THEN seed.time_of_sale_day(u.u_time) ELSE seed.time_of_day(u.u_time) END) AS ordered_at,
           -- A fifth of checkouts come from people who signed up in the last few
           -- weeks, half from a loyal twelfth of users (every twelfth hundred of
           -- ids), the rest from anyone. That gives many one-time buyers and a few
           -- heavy ones. The position within the hundred makes it a user of the market.
           100 * CASE WHEN u.u_who < 0.20 THEN d.n_users_so_far / 100 - 1 - FLOOR(u.u_user * 0.03 * d.n_users_so_far / 100)::INT
                      WHEN u.u_who < 0.70 THEN FLOOR(u.u_user * (d.n_users_so_far / 1200))::INT * 12
                      ELSE FLOOR(u.u_user * d.n_users_so_far / 100)::INT END
             + m.slots[1 + FLOOR(u.u_slot * m.share)::INT] AS user_id
    FROM seed.days AS d
    JOIN seed.markets AS m USING (market_code)
    JOIN (SELECT market_code, MAX(n_selling) AS n_selling FROM seed.shops GROUP BY market_code) AS n USING (market_code)
    CROSS JOIN LATERAL (
      SELECT RANDOM() AS u_time, RANDOM() AS u_who, RANDOM() AS u_user, RANDOM() AS u_slot, RANDOM() AS u_platform, RANDOM() AS u_cod_mode,
             RANDOM() AS u_cod, RANDOM() AS u_orders, RANDOM() AS u_method, RANDOM() AS u_cart, RANDOM() AS u_address,
             RANDOM() AS u_paid, RANDOM() AS u_pay_delay, RANDOM() AS u_fail
      FROM GENERATE_SERIES(1, d.n_checkouts)
    ) AS u
  ) AS r
) AS x
JOIN seed.pay_slots AS ps ON ps.market_code = x.market_code AND ps.slot = CASE WHEN x.is_cod THEN 100 ELSE FLOOR(x.u_method * 100)::INT END;

ANALYZE seed.checkouts;

-- A user cannot buy before signing up. Sign-up and checkout times were drawn
-- separately, so where the first checkout falls earlier on the sign-up day,
-- the sign-up moves to just before it.
UPDATE seed.users AS u
SET created_at = f.first_at - INTERVAL '1 minute' * (3 + 20 * RANDOM())
FROM (SELECT user_id, MIN(ordered_at) AS first_at FROM seed.checkouts GROUP BY user_id) AS f
WHERE f.user_id = u.user_id AND u.created_at > f.first_at - INTERVAL '3 minutes';

-- ------------------------------------------------------------------- orders
-- One order per shop in the checkout. Half of all orders go to the largest 3%
-- of the market's shops, the larger of those the more; the other half to the
-- long tail. Two orders of a checkout that draw the same shop become one,
-- which is why a checkout is not asked how many orders it has but counted.
CREATE UNLOGGED TABLE seed.orders_placed AS
SELECT ROW_NUMBER() OVER (ORDER BY o.checkout_id, o.shop_id) AS order_id, o.checkout_id, o.user_id, o.shop_id, o.market_code, o.day_no, o.month_no, o.ordered_at, o.is_cod,
       o.campaign_id, o.enrolled_share, o.payment_method_id, o.fee_rate, o.u_address, o.never_paid, o.paid_raw, o.expires_raw, s.n_products, s.first_product_id,
       s.shop_type, d.local_date,
       CASE WHEN o.u_lines < 0.52 THEN 1 WHEN o.u_lines < 0.79 THEN 2 WHEN o.u_lines < 0.91 THEN 3 WHEN o.u_lines < 0.96 THEN 4 ELSE 5 END AS n_lines,
       -- Bought from the shop's live stream, if it was on air.
       CASE WHEN o.ordered_at BETWEEN ls.started_at AND ls.ended_at AND o.u_source < 0.6 THEN ls.live_session_id END AS live_session_id,
       CASE WHEN o.u_source < 0.04 THEN 'affiliate' WHEN o.u_source < 0.36 THEN 'search' ELSE 'organic' END AS drawn_source
FROM (
  SELECT DISTINCT ON (r.checkout_id, x.shop_id) r.*, x.shop_id
  FROM (
    SELECT c.checkout_id, k, c.user_id, c.market_code, c.day_no, c.month_no, c.ordered_at, c.is_cod, c.campaign_id, c.enrolled_share, u.u_source,
           c.payment_method_id, c.fee_rate, c.u_address, c.never_paid, c.paid_raw, c.expires_raw,
           -- Buyers in some markets put more in the basket.
           1 - POWER(1 - u.u_lines, m.basket) AS u_lines,
           CASE WHEN u.u_tier < 0.5 THEN FLOOR(h.n_head * POWER(u.u_rank, 1.5))::INT
                ELSE h.n_head + FLOOR((c.n_selling - h.n_head) * POWER(u.u_rank, 2.2))::INT END AS rank_no
    FROM seed.checkouts AS c
    JOIN seed.markets AS m USING (market_code)
    CROSS JOIN LATERAL (SELECT GREATEST(1, ROUND(c.n_selling * 0.03))::INT AS n_head) AS h
    CROSS JOIN LATERAL GENERATE_SERIES(1, c.n_orders) AS k
    CROSS JOIN LATERAL (SELECT RANDOM() AS u_tier, RANDOM() AS u_rank, RANDOM() AS u_lines, RANDOM() AS u_source WHERE k > 0) AS u
  ) AS r
  JOIN seed.shops AS s1 ON s1.market_code = r.market_code AND s1.rank_no = r.rank_no
  -- The shop four ranks up, which is always open (see 13-accounts.sql).
  LEFT JOIN seed.shops AS s2 ON s2.market_code = r.market_code AND s2.rank_no = r.rank_no - 4
  CROSS JOIN LATERAL (SELECT CASE WHEN r.ordered_at >= s1.active_from AND r.ordered_at < s1.active_to THEN s1.shop_id ELSE s2.shop_id END AS shop_id) AS x
  ORDER BY r.checkout_id, x.shop_id, r.k
) AS o
JOIN seed.shops AS s USING (shop_id)
JOIN seed.days AS d ON d.market_code = o.market_code AND d.day_no = o.day_no
LEFT JOIN seed.live_sessions AS ls ON ls.shop_id = o.shop_id AND ls.day_no = o.day_no;

ANALYZE seed.orders_placed;

-- -------------------------------------------------------------- order lines
-- A line takes one of the shop's products, the best sellers far more often
-- than the rest, and one of its variants. It sells at the campaign price if
-- the product is enrolled in the event of the day, else at the shop's
-- promotion price if one is running, else at the regular price of that moment.
-- Each row also carries the sums over its order, which saves grouping later.
-- (The draws are in a subquery, not a WITH query: a WITH query that calls
-- random() is written out in full before it is read.)
CREATE UNLOGGED TABLE seed.items AS
WITH priced AS (
  SELECT l.order_id, l.user_id, l.shop_id, l.market_code, l.ordered_at, l.local_date, l.live_session_id, l.line_no, p.product_id, p.l1_id, p.days_to_ship,
         v.variant_id, v.original_price, x.quantity, p.weight_grams * x.quantity AS weight_grams, cr.rate AS commission_rate,
         CASE WHEN x.campaign_price < v.lowest_price THEN l.campaign_id END AS campaign_id,
         CASE WHEN x.campaign_price < v.lowest_price THEN 'campaign' WHEN pi.variant_id IS NOT NULL THEN 'shop_promotion' ELSE 'regular' END AS price_source,
         CASE WHEN x.campaign_price < v.lowest_price THEN x.campaign_price WHEN pi.variant_id IS NOT NULL THEN pi.promotion_price ELSE x.regular_price END AS unit_price
  FROM (
    SELECT d.*, CASE WHEN d.ordered_at >= p1.valid_from AND d.ordered_at < p1.valid_to THEN p1.product_id ELSE p1.product_id - 1 END AS product_id
    FROM (
      SELECT o.order_id, o.user_id, o.shop_id, o.market_code, o.ordered_at, o.campaign_id, o.enrolled_share, o.live_session_id, o.shop_type, o.local_date, n AS line_no,
             o.first_product_id + FLOOR(o.n_products * POWER(RANDOM(), 2.4))::INT AS drawn_product_id, RANDOM() AS u_variant, RANDOM() AS u_quantity
      FROM seed.orders_placed AS o CROSS JOIN LATERAL GENERATE_SERIES(1, o.n_lines) AS n
    ) AS d
    JOIN seed.products AS p1 ON p1.product_id = d.drawn_product_id
  ) AS l
  JOIN seed.products AS p USING (product_id)
  JOIN seed.variants AS v ON v.variant_id = p.first_variant_id + FLOOR(p.n_variants * POWER(l.u_variant, 1.6))::INT
  -- The commission rate of the day, for the market, the product's top-level category and the kind of shop.
  JOIN seed.commission AS cr ON cr.market_code = l.market_code AND cr.l1_id = p.l1_id AND cr.shop_type = l.shop_type
                            AND l.local_date >= cr.effective_from AND (cr.effective_to IS NULL OR l.local_date <= cr.effective_to)
  LEFT JOIN seed.promo_items AS pi ON pi.variant_id = v.variant_id AND NOT pi.is_cancelled AND l.ordered_at >= pi.starts_at AND l.ordered_at < pi.ends_at
  CROSS JOIN LATERAL (
    SELECT CASE WHEN l.u_quantity < 0.80 THEN 1 WHEN l.u_quantity < 0.93 THEN 2 WHEN l.u_quantity < 0.975 THEN 3 ELSE 4 + FLOOR((l.u_quantity - 0.975) * 120)::INT END AS quantity,
           CASE WHEN v.changed_at IS NOT NULL AND l.ordered_at < v.changed_at THEN v.old_price ELSE v.price END AS regular_price,
           -- Whether a product is enrolled in a campaign, and how deep its discount is, depends only on
           -- the product and the campaign, so every line agrees (and so does 23-catalogue-tables.sql).
           CASE WHEN l.campaign_id IS NOT NULL AND seed.h(p.product_id, l.campaign_id::INT) < l.enrolled_share
                THEN seed.price_point(v.lowest_price::FLOAT8 * (0.90 - 0.35 * seed.h(p.product_id * 31 + 7, l.campaign_id::INT)), v.currency_code) END AS campaign_price
  ) AS x
), deduplicated AS (
  -- A variant appears once per order.
  SELECT DISTINCT ON (order_id, variant_id) * FROM priced ORDER BY order_id, variant_id, line_no
)
SELECT ROW_NUMBER() OVER (ORDER BY order_id, variant_id) AS order_item_id,
       ROW_NUMBER() OVER o AS item_no, d.*,
       SUM(d.unit_price * d.quantity) OVER o_all AS items_amount, MAX(d.days_to_ship) OVER o_all AS order_days_to_ship,
       SUM(d.weight_grams) OVER o_all AS order_weight_grams, COUNT(*) OVER o_all AS order_lines, SUM(d.quantity) OVER o_all AS order_units,
       BOOL_OR(d.campaign_id IS NOT NULL) OVER o_all AS order_in_campaign,
       SUM(d.commission_rate * d.unit_price * d.quantity) OVER o_all AS order_commission_goods
FROM deduplicated AS d
WINDOW o AS (PARTITION BY d.order_id ORDER BY d.variant_id), o_all AS (PARTITION BY d.order_id);

-- The sums over each order, for the sessions that need them without the lines.
CREATE UNLOGGED TABLE seed.order_goods AS
SELECT order_id, items_amount, order_days_to_ship, order_weight_grams, order_lines, order_units, order_in_campaign, order_commission_goods FROM seed.items WHERE item_no = 1;

ANALYZE seed.users, seed.items, seed.order_goods;
