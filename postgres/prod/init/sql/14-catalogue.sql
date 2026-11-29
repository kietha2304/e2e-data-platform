-- Products and variants as working tables, the shops' own promotions and
-- their live sessions. Order lines are drawn from these in 15-orders.sql.

-- How many listings each shop has, scaled so that they add up to n_products,
-- and the ids they get: a shop's products are numbered consecutively.
ALTER TABLE seed.shops ADD COLUMN n_products INT, ADD COLUMN first_product_id BIGINT;
UPDATE seed.shops AS s SET n_products = x.n_products, first_product_id = x.first_product_id
FROM (
  SELECT shop_id, n_products, 1 + COALESCE(SUM(n_products) OVER (ORDER BY shop_id ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS first_product_id
  FROM (
    SELECT s.shop_id, CASE WHEN s.status = 'pending_review' THEN 1 + (s.shop_id % 3)::INT
                           ELSE GREATEST(2, ROUND(s.size_raw * p.n_products / SUM(s.size_raw) OVER ()))::INT END AS n_products
    FROM seed.shops AS s CROSS JOIN seed.params AS p
  ) AS sized
) AS x
WHERE x.shop_id = s.shop_id;

-- A shop's products are numbered by how well they sell: position 0 sells best.
-- Every fourth position holds a product with a start or an end inside the
-- seeded year (listed during it, delisted, banned) or one that was never
-- listed (draft, waiting for review). An order line drawn for such a product
-- outside its selling period goes to the product one position up instead.
CREATE UNLOGGED TABLE seed.products AS
WITH drawn AS (
  SELECT s.shop_id, s.market_code, s.status AS shop_status, s.shop_type, s.joined_at, s.verified_at, s.active_from, s.active_to,
         s.first_product_id + pos AS product_id, pos,
         s.status = 'pending_review' OR pos % 4 = 3 AS is_dated,
         CASE WHEN RANDOM() < 0.78 THEN s.main_l1 ELSE s.second_l1 END AS l1_id, s.brand_id AS shop_brand_id, s.price_factor,
         p.year_start, p.seeded_at, GREATEST(p.year_start, s.active_from) AS selling_from, LEAST(p.seeded_at, s.active_to) AS selling_to,
         RANDOM() AS u_kind, RANDOM() AS u_listed, RANDOM() AS u_end, RANDOM() AS u_review, RANDOM() AS u_leaf, RANDOM() AS u_brand,
         RANDOM() AS u_brand_pick, RANDOM() AS u_days, RANDOM() AS u_variants, RANDOM() AS u_word, RANDOM() AS u_condition,
         RANDOM_NORMAL(0, 1) AS z_price, RANDOM_NORMAL(0, 0.5) AS z_weight
  FROM seed.shops AS s CROSS JOIN seed.params AS p CROSS JOIN LATERAL GENERATE_SERIES(0, s.n_products - 1) AS pos
), kinds AS (
  SELECT d.*,
         CASE WHEN d.shop_status = 'pending_review' THEN CASE WHEN d.u_kind < 0.4 THEN 'draft' ELSE 'pending_review' END
              WHEN NOT d.is_dated THEN 'evergreen'
              WHEN d.u_kind < 0.55 THEN 'new' WHEN d.u_kind < 0.77 THEN 'delisted' WHEN d.u_kind < 0.82 THEN 'banned'
              WHEN d.u_kind < 0.90 THEN 'draft' ELSE 'pending_review' END AS kind
  FROM drawn AS d
), timed AS (
  SELECT k.*,
         CASE WHEN k.kind IN ('draft', 'pending_review') THEN NULL
              WHEN k.kind = 'new' THEN k.selling_from + (k.selling_to - k.selling_from) * k.u_listed
              -- A shop that joined during the year lists its first products between being verified and starting to sell.
              WHEN k.verified_at >= k.year_start - INTERVAL '2 hours' THEN k.verified_at + INTERVAL '45 hours' * k.u_listed
              ELSE k.verified_at + (k.year_start - INTERVAL '1 hour' - k.verified_at) * k.u_listed END AS listed_at,
         CASE WHEN k.kind IN ('delisted', 'banned') THEN k.selling_from + (k.selling_to - k.selling_from) * k.u_end
              -- When a shop closes, the system delists what it still had on sale.
              WHEN k.shop_status = 'closed' AND k.kind IN ('evergreen', 'new') THEN k.active_to END AS ended_at
  FROM kinds AS k
)
SELECT t.product_id, t.shop_id, t.market_code, t.pos, t.l1_id, c.leaf_ids[x.leaf_no] AS category_id, x.brand_id,
       COALESCE(b.name || ' ', '') || c.leaf_names[x.leaf_no] || ' '
         || (ARRAY['Premium', 'Original', 'Korean Style', 'New Arrival', 'Best Seller', 'High Quality', 'Limited Edition', 'Classic', 'Everyday',
                   'Pro', 'Lite', 'Plus', 'Value Pack', 'Local Seller', 'Ready Stock', 'Import Quality'])[1 + FLOOR(t.u_word * 16)::INT]
         || ' ' || CHR(65 + (t.product_id % 26)::INT) || (100 + (t.product_id * 7) % 900) AS title,
       CASE WHEN t.u_condition < 0.015 THEN 'used' ELSE 'new' END AS condition,
       CASE WHEN t.kind IN ('draft', 'pending_review') THEN t.kind
            WHEN t.kind = 'banned' THEN 'banned'
            WHEN t.ended_at IS NOT NULL THEN 'delisted' ELSE 'active' END AS status,
       t.kind, t.shop_status,
       x.days_to_ship, x.days_to_ship >= 7 AS is_pre_order,
       GREATEST(20, ROUND(c.grams * EXP(t.z_weight)))::INT AS weight_grams,
       t.listed_at, t.ended_at,
       COALESCE(t.listed_at, 'infinity') AS valid_from, COALESCE(t.ended_at, 'infinity') AS valid_to,
       CASE WHEN t.listed_at IS NULL THEN GREATEST(t.joined_at + INTERVAL '5 minutes', t.seeded_at - INTERVAL '20 days' * t.u_review * t.u_review)
            ELSE GREATEST(t.joined_at + INTERVAL '5 minutes', t.listed_at - INTERVAL '1 hour' * (2 + 46 * t.u_review)) END AS created_at,
       -- Price of the first variant in US dollars: log-normal around the category's level.
       GREATEST(0.4, c.price_usd * EXP(c.spread * t.z_price) * t.price_factor * m.price_level) AS price_usd,
       c.options, x.n_variants,
       1 + COALESCE(SUM(x.n_variants) OVER (ORDER BY t.product_id ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS first_variant_id
FROM timed AS t
JOIN seed.l1 AS c USING (l1_id)
JOIN seed.markets AS m USING (market_code)
CROSS JOIN LATERAL (
  SELECT 1 + FLOOR(t.u_leaf * CARDINALITY(c.leaf_ids))::INT AS leaf_no,
         -- A mall shop sells its own brand; a third of other listings carry a brand of their category.
         CASE WHEN t.shop_brand_id IS NOT NULL THEN t.shop_brand_id WHEN t.u_brand < 0.35 THEN t.l1_id + 16 * FLOOR(t.u_brand_pick * 75)::INT END AS brand_id,
         CASE WHEN t.u_days < 0.20 THEN 1 WHEN t.u_days < 0.70 THEN 2 WHEN t.u_days < 0.92 THEN 3 WHEN t.u_days < 0.96 THEN 5
              ELSE 7 + FLOOR((t.u_days - 0.96) * 200)::INT END AS days_to_ship,
         CASE WHEN t.u_variants < 0.45 THEN 1 WHEN t.u_variants < 0.65 THEN 2 WHEN t.u_variants < 0.80 THEN 3 WHEN t.u_variants < 0.90 THEN 4 ELSE 6 END AS n_variants
) AS x
LEFT JOIN brands AS b ON b.brand_id = x.brand_id;

-- Variants. A product's variants are numbered consecutively; the first sells
-- best. One in eight of the listed ones changed price once during the year:
-- old_price is what they cost before changed_at.
CREATE UNLOGGED TABLE seed.variants AS
SELECT v.*,
       CASE WHEN v.u_original < 0.55 THEN seed.price_point(GREATEST(v.price, COALESCE(v.old_price, 0))::FLOAT8 / (1 - v.markdown), v.currency_code)
            ELSE GREATEST(v.price, COALESCE(v.old_price, 0)) END AS original_price,
       LEAST(v.price, COALESCE(v.old_price, v.price)) AS lowest_price
FROM (
  SELECT r.variant_id, r.product_id, r.shop_id, r.market_code, r.currency_code, r.v_no, r.options, r.created_at, r.u_original, r.u_name,
         0.05 + 0.45 * r.u_markdown * r.u_markdown AS markdown, r.u_active >= 0.04 AS is_active,
         seed.price_point(r.local_price, r.currency_code) AS price,
         CASE WHEN r.changed_at IS NOT NULL AND seed.price_point(r.local_price * r.change, r.currency_code) <> seed.price_point(r.local_price, r.currency_code)
              THEN seed.price_point(r.local_price * r.change, r.currency_code) END AS old_price,
         CASE WHEN seed.price_point(r.local_price * r.change, r.currency_code) <> seed.price_point(r.local_price, r.currency_code) THEN r.changed_at END AS changed_at
  FROM (
    SELECT p.first_variant_id + n - 1 AS variant_id, p.product_id, p.shop_id, p.market_code, m.currency_code, n AS v_no, p.options, p.created_at,
           -- Larger packs, sizes and storage cost more; colours cost the same.
           p.price_usd / m.usd_rate * (1 + (n - 1) * CASE p.options WHEN 'pack' THEN 0.85 WHEN 'device' THEN 0.18 WHEN 'size' THEN 0.12 ELSE 0 END) AS local_price,
           0.82 + 0.4 * RANDOM() AS change,
           CASE WHEN p.listed_at IS NOT NULL AND RANDOM() < 0.12
                THEN GREATEST(p.listed_at, s.year_start) + (LEAST(s.seeded_at, p.valid_to) - GREATEST(p.listed_at, s.year_start)) * RANDOM() END AS changed_at,
           RANDOM() AS u_original, RANDOM() AS u_markdown, RANDOM() AS u_active, RANDOM() AS u_name
    FROM seed.products AS p
    JOIN seed.markets AS m USING (market_code)
    CROSS JOIN seed.params AS s
    CROSS JOIN LATERAL GENERATE_SERIES(1, p.n_variants) AS n
  ) AS r
) AS v;

-- ------------------------------------------------------- shop promotions
-- A shop that runs promotions has two to eight a year, one in each equal
-- stretch of its selling time, so that they never overlap. A promotion lasts
-- one to three weeks and covers a run of the shop's products.
CREATE UNLOGGED TABLE seed.promos AS
SELECT ROW_NUMBER() OVER (ORDER BY x.starts_at - INTERVAL '3 days', s.shop_id) AS shop_promotion_id, s.shop_id, s.n_products, s.first_product_id,
       CASE WHEN x.u_type < 0.70 THEN 'discount' WHEN x.u_type < 0.88 THEN 'bundle_deal' ELSE 'add_on_deal' END AS promotion_type,
       x.starts_at, x.starts_at + x.duration AS ends_at, x.u_cancel < 0.04 AS is_cancelled,
       GREATEST(s.joined_at, x.starts_at - INTERVAL '1 hour' * (4 + 68 * x.u_cancel)) AS created_at,
       0.05 + 0.25 * x.u_depth AS depth, 1 + FLOOR(x.u_products * LEAST(12, s.n_products))::INT AS n_promo_products, x.u_first
FROM (
  SELECT s.*, GREATEST(p.year_start, s.active_from) AS selling_from,
         (LEAST(p.seeded_at + INTERVAL '10 days', s.active_to) - GREATEST(p.year_start, s.active_from)) / (2 + s.shop_id % 7) AS stretch
  FROM seed.shops AS s CROSS JOIN seed.params AS p
  WHERE s.has_promotions AND LEAST(p.seeded_at, s.active_to) - GREATEST(p.year_start, s.active_from) > INTERVAL '40 days'
) AS s
CROSS JOIN LATERAL GENERATE_SERIES(0, (1 + s.shop_id % 7)::INT) AS k
CROSS JOIN LATERAL (SELECT RANDOM() AS u_start, RANDOM() AS u_duration, RANDOM() AS u_type, RANDOM() AS u_cancel, RANDOM() AS u_depth, RANDOM() AS u_products, RANDOM() AS u_first) AS u
CROSS JOIN LATERAL (
  SELECT LEAST(INTERVAL '24 hours' * (5 + 16 * u.u_duration), s.stretch * 0.6) AS duration,
         s.selling_from + s.stretch * k + s.stretch * 0.4 * u.u_start AS starts_at, u.*
) AS x;

-- The variants in each promotion: every variant of a run of the shop's
-- products that are always on sale.
CREATE UNLOGGED TABLE seed.promo_items AS
SELECT ROW_NUMBER() OVER (ORDER BY pr.shop_promotion_id, v.variant_id) AS shop_promotion_item_id, pr.shop_promotion_id, v.variant_id,
       pr.starts_at, pr.ends_at, pr.is_cancelled, pr.created_at,
       seed.price_point(v.lowest_price::FLOAT8 * (1 - pr.depth), v.currency_code) AS promotion_price,
       CASE WHEN v.variant_id % 3 = 0 THEN 1 + (v.variant_id % 5)::INT END AS purchase_limit
FROM seed.promos AS pr
CROSS JOIN LATERAL GENERATE_SERIES(0, pr.n_promo_products - 1) AS j
JOIN seed.products AS p ON p.product_id = pr.first_product_id + (FLOOR(pr.u_first * pr.u_first * pr.n_products)::INT + j) % pr.n_products AND p.kind = 'evergreen'
JOIN seed.variants AS v ON v.product_id = p.product_id
WHERE seed.price_point(v.lowest_price::FLOAT8 * (1 - pr.depth), v.currency_code) < v.lowest_price;

-- ---------------------------------------------------------- live sessions
-- A shop that sells live streams on about one evening in five, from around
-- 19:30 local time for one to three hours.
CREATE UNLOGGED TABLE seed.live_sessions AS
SELECT ROW_NUMBER() OVER (ORDER BY x.started_at, s.shop_id) AS live_session_id, s.shop_id, d.day_no, x.started_at, x.started_at + x.duration AS ended_at,
       s.f, s.shop_type, RANDOM() AS u_viewers
FROM seed.shops AS s
JOIN seed.days AS d USING (market_code)
CROSS JOIN seed.params AS p
CROSS JOIN LATERAL (SELECT d.day_start + INTERVAL '1 hour' * (19 + 1.5 * RANDOM()) AS started_at, INTERVAL '1 hour' * (1 + 2 * RANDOM()) AS duration) AS x
WHERE s.does_live AND seed.h(s.shop_id, d.day_no) < 0.2
  AND d.day_start > s.active_from + INTERVAL '1 day' AND d.day_start < s.active_to - INTERVAL '1 day' AND x.started_at < p.seeded_at;

ANALYZE seed.shops, seed.products, seed.variants, seed.promos, seed.promo_items, seed.live_sessions;
