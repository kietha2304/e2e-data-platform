-- Users and shops, as working tables. The users and shops tables themselves
-- are loaded later, once balances and counters are known.

-- user_id follows sign-up time, so the users that exist on a day are exactly
-- ids 1 to n_users_so_far. The market is given by the id (see seed.user_slots).
CREATE UNLOGGED TABLE seed.users AS
-- Signed up in the two years before the seeded one, evenly.
SELECT i::BIGINT AS user_id, p.year_start - INTERVAL '730 days' * (1 - (i - RANDOM()) / n.n_before) AS created_at
FROM seed.params AS p
CROSS JOIN LATERAL (SELECT FLOOR(p.n_users * 0.35 / 100)::INT * 100 AS n_before) AS n
CROSS JOIN LATERAL GENERATE_SERIES(1, n.n_before) AS i
UNION ALL
-- Signed up during it, day by day.
SELECT i, d.day_start + INTERVAL '24 hours' * (d.day_fraction * (i - d.first_id + 1 - RANDOM()) / (d.n_users_so_far - d.first_id + 1))
FROM (
  SELECT day_no, day_start, day_fraction, n_users_so_far,
         COALESCE(LAG(n_users_so_far) OVER (ORDER BY day_no), FLOOR(p.n_users * 0.35 / 100)::INT * 100) + 1 AS first_id
  FROM seed.days CROSS JOIN seed.params AS p WHERE market_code = 'ID'
) AS d
CROSS JOIN LATERAL GENERATE_SERIES(d.first_id, d.n_users_so_far) AS i;

-- Shops. Each market's shops that can sell are ranked by how much they sell:
-- rank_no 0 is the largest. Of every twelve consecutive ranks, the last four
-- hold the shops with a start or an end inside the seeded year: those that
-- joined during it, closed, were suspended or are on holiday. An order drawn
-- for such a shop outside its selling period goes to the shop four ranks up
-- instead, which is always open (see 15-orders.sql).
CREATE UNLOGGED TABLE seed.shops AS
WITH drawn AS (
  SELECT m.market_code, m.share, m.cities, m.slots, g AS rank_no, n.n_selling, g >= n.n_selling AS is_pending,
         g::FLOAT8 / n.n_selling AS f, g < n.n_selling AND (g / 4) % 3 = 2 AS is_dated,
         p.year_start, p.seeded_at, p.n_users,
         -- What kind of shop it is, which programmes it is in and whether it advertises are spread evenly over the
         -- ranks instead of drawn: with a few large shops making half the sales, chance would otherwise decide
         -- how much of a small market's sales pays a service fee.
         MOD(g * 0.6180339887 + ASCII(m.market_code) * 0.37, 1) AS u_type, MOD(g * 0.7548776662 + 0.21, 1) AS u_free, MOD(g * 0.5698402910 + 0.63, 1) AS u_cashback,
         MOD(g * 0.8191725134 + 0.47, 1) AS u_ads, MOD(g * 0.6710436067 + 0.85, 1) AS u_fulfil,
         RANDOM() AS u_kind, RANDOM() AS u_joined, RANDOM() AS u_verify, RANDOM() AS u_end, RANDOM() AS u_cross,
         RANDOM() AS u_from, RANDOM() AS u_fc, RANDOM() AS u_l1,
         RANDOM() AS u_l2, RANDOM() AS u_brand, RANDOM() AS u_live, RANDOM() AS u_voucher, RANDOM() AS u_promo,
         RANDOM() AS u_city, RANDOM() AS u_owner, RANDOM() AS u_slot, RANDOM() AS u_name, RANDOM() AS u_payout,
         RANDOM_NORMAL(0, 0.8) AS z_late, RANDOM_NORMAL(0, 1.0) AS z_chat, RANDOM_NORMAL(0, 0.25) AS z_price, RANDOM_NORMAL(0, 0.6) AS z_size
  FROM seed.markets AS m CROSS JOIN seed.params AS p
  CROSS JOIN LATERAL (SELECT GREATEST(12, ROUND(p.n_shops * m.share / 100.0 * 0.97)::INT / 4 * 4) AS n_selling,
                             GREATEST(1, ROUND(p.n_shops * m.share / 100.0 * 0.03))::INT AS n_pending) AS n
  CROSS JOIN LATERAL GENERATE_SERIES(0, n.n_selling + n.n_pending - 1) AS g
), typed AS (
  SELECT d.*,
         -- Mall and preferred shops are mostly among the large ones: 3% and 9% of all shops.
         CASE WHEN d.is_pending THEN 'standard'
              WHEN d.u_type < CASE WHEN d.f < 0.02 THEN 0.60 WHEN d.f < 0.10 THEN 0.10 ELSE 0.008 END THEN 'mall'
              WHEN d.u_type < CASE WHEN d.f < 0.02 THEN 0.90 WHEN d.f < 0.10 THEN 0.45 ELSE 0.075 END THEN 'preferred'
              ELSE 'standard' END AS shop_type,
         CASE WHEN d.is_pending THEN 'pending_review'
              WHEN NOT d.is_dated OR d.f < 0.10 THEN 'active'
              WHEN d.u_kind < 0.09 THEN 'closed' WHEN d.u_kind < 0.135 THEN 'suspended' WHEN d.u_kind < 0.21 THEN 'on_holiday'
              ELSE 'active' END AS status
  FROM drawn AS d
), dated AS (
  SELECT t.*,
         CASE WHEN t.is_pending THEN t.seeded_at - INTERVAL '6 days' * t.u_joined
              -- Joined during the seeded year, early enough to have been verified and to have listed products since.
              WHEN t.is_dated AND t.status = 'active' THEN t.year_start + INTERVAL '355 days' * t.u_joined
              ELSE t.year_start - INTERVAL '12 days' - INTERVAL '658 days' * t.u_joined END AS joined_at,
         CASE t.status WHEN 'closed' THEN t.year_start + INTERVAL '20 days' + (t.seeded_at - t.year_start - INTERVAL '21 days') * t.u_end
                       WHEN 'suspended' THEN t.year_start + INTERVAL '20 days' + (t.seeded_at - t.year_start - INTERVAL '21 days') * t.u_end
                       WHEN 'on_holiday' THEN t.seeded_at - INTERVAL '12 days' * t.u_end END AS ended_at,
         t.shop_type <> 'mall' AND t.u_cross < 0.085 AS is_cross_border
  FROM typed AS t
)
SELECT ROW_NUMBER() OVER (ORDER BY d.joined_at) AS shop_id,
       d.market_code, CASE WHEN NOT d.is_pending THEN d.rank_no END AS rank_no, d.n_selling, d.f, d.shop_type, d.status,
       d.joined_at,
       -- Verified by the platform half a day to four days after joining, and selling two days later.
       d.joined_at + INTERVAL '24 hours' * (0.5 + 3.5 * d.u_verify) AS verified_at,
       CASE WHEN d.is_pending THEN 'infinity' ELSE d.joined_at + INTERVAL '24 hours' * (2.5 + 3.5 * d.u_verify) END AS active_from,
       COALESCE(d.ended_at, 'infinity') AS active_to, d.ended_at,
       -- An owner who signed up at least a day before the shop opened (see seed.users for how ids follow time).
       100 * FLOOR(d.u_owner * GREATEST(1, FLOOR(FLOOR(d.n_users * 0.35 / 100) * LEAST(1, EXTRACT(EPOCH FROM d.joined_at - INTERVAL '1 day' - (d.year_start - INTERVAL '730 days')) / (730 * 86400.0)))))::BIGINT
         + d.slots[1 + FLOOR(d.u_slot * d.share)::INT] AS owner_user_id,
       d.is_cross_border,
       CASE WHEN d.is_cross_border THEN (ARRAY['CN', 'CN', 'CN', 'CN', 'CN', 'CN', 'CN', 'KR', 'KR', 'JP', 'HK', 'TW'])[1 + FLOOR(d.u_from * 12)::INT] ELSE d.market_code END AS ships_from_country,
       -- Stock in the platform's fulfilment centres is for local shops, mostly the larger ones.
       CASE WHEN NOT d.is_cross_border AND NOT d.is_pending AND d.u_fulfil < CASE d.shop_type WHEN 'mall' THEN 0.45 WHEN 'preferred' THEN 0.25 ELSE 0.07 END
            THEN (SELECT fc.fulfilment_centre_id FROM seed.fcs AS fc WHERE fc.market_code = d.market_code
                  ORDER BY fc.fulfilment_centre_id OFFSET FLOOR(d.u_fc * d.u_fc * (SELECT COUNT(*) FROM seed.fcs AS x WHERE x.market_code = d.market_code))::INT LIMIT 1) END AS fulfilment_centre_id,
       NOT d.is_pending AND d.u_free < CASE d.shop_type WHEN 'mall' THEN 0.85 WHEN 'preferred' THEN 0.72 ELSE 0.30 + 0.30 * (1 - d.f) END AS in_free_shipping_programme,
       NOT d.is_pending AND d.u_cashback < CASE d.shop_type WHEN 'mall' THEN 0.40 WHEN 'preferred' THEN 0.30 ELSE 0.05 + 0.12 * (1 - d.f) END AS in_cashback_programme,
       l1.l1_id AS main_l1, l2.l1_id AS second_l1,
       -- A mall shop is the official store of one authorised brand of its category (see brands in 11-categories.sql).
       CASE WHEN d.shop_type = 'mall' THEN l1.l1_id + 16 * (3 + 8 * FLOOR(d.u_brand * 9)::INT) END AS brand_id,
       -- Share of the shop's orders it ships late, and its typical time to answer a chat, in seconds.
       CASE d.shop_type WHEN 'mall' THEN 0.025 WHEN 'preferred' THEN 0.045 ELSE LEAST(0.5, 0.09 * EXP(d.z_late)) END AS late_rate,
       CASE d.shop_type WHEN 'mall' THEN 90 WHEN 'preferred' THEN 240 ELSE 2400 END * EXP(d.z_chat * CASE WHEN d.shop_type = 'standard' THEN 1 ELSE 0.5 END) AS chat_seconds,
       EXP(d.z_price) AS price_factor,
       -- Listings before scaling: more in large and in mall shops.
       CASE d.shop_type WHEN 'mall' THEN 120 WHEN 'preferred' THEN 60 ELSE 18 END * EXP(d.z_size) * (1.6 - d.f) AS size_raw,
       d.status = 'active' AND NOT d.is_pending AND d.u_ads < CASE d.shop_type WHEN 'mall' THEN 0.60 WHEN 'preferred' THEN 0.45 ELSE 0.12 END + CASE WHEN d.f < 0.10 THEN 0.25 ELSE 0 END AS is_advertiser,
       NOT d.is_pending AND d.u_live < CASE d.shop_type WHEN 'mall' THEN 0.20 WHEN 'preferred' THEN 0.15 ELSE 0.03 END AS does_live,
       NOT d.is_pending AND d.u_voucher < CASE WHEN d.shop_type = 'standard' THEN 0.35 ELSE 0.70 END AS has_vouchers,
       NOT d.is_pending AND d.u_promo < CASE WHEN d.shop_type = 'standard' THEN 0.30 ELSE 0.65 END AS has_promotions,
       -- Where parcels are handed over: a city of the market, or of the country a cross-border shop ships from.
       CASE WHEN NOT d.is_cross_border THEN d.cities[1 + FLOOR(d.u_city * d.u_city * CARDINALITY(d.cities))::INT]
            ELSE (ARRAY['Shenzhen', 'Guangzhou', 'Yiwu', 'Hangzhou', 'Shenzhen', 'Guangzhou', 'Dongguan', 'Seoul', 'Seoul', 'Tokyo', 'Hong Kong', 'Taipei'])[1 + FLOOR(d.u_from * 12)::INT] END AS city,
       d.u_name, d.u_payout
FROM dated AS d
JOIN seed.l1_slots AS l1 ON l1.slot = FLOOR(d.u_l1 * 100)::INT
JOIN seed.l1_slots AS l2 ON l2.slot = FLOOR(d.u_l2 * 100)::INT;

ANALYZE seed.users, seed.shops;
