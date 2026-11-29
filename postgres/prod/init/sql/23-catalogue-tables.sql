-- The catalogue and what hangs off it: products, product_variants,
-- product_price_history, product_status_history, shop_promotions,
-- shop_promotion_items, campaign_products, live_sessions, and the shops'
-- shop_status_history and shop_staff. Runs beside 20-lifecycle.sql.

INSERT INTO products (product_id, shop_id, category_id, brand_id, title, condition, status, days_to_ship, is_pre_order, weight_grams, listed_at, created_at, updated_at)
SELECT product_id, shop_id, category_id, brand_id, title, condition, status, days_to_ship, is_pre_order, weight_grams, listed_at, created_at,
       GREATEST(created_at, listed_at, ended_at)
FROM seed.products ORDER BY product_id;

-- What a product's variants differ in depends on its category: colour and
-- size for clothes, colour and storage for devices, pack size for groceries.
INSERT INTO product_variants (variant_id, product_id, sku, variant_name, original_price, price, is_active, created_at, updated_at)
SELECT v.variant_id, v.product_id,
       UPPER(LEFT(v.options, 3)) || '-' || v.shop_id || '-' || LPAD(p.pos::TEXT, 4, '0') || '-' || v.v_no,
       CASE WHEN p.n_variants = 1 THEN 'Default'
            WHEN v.options = 'apparel' THEN o.colours[1 + (k.a + k.shift) % 8] || ' / ' || (ARRAY['S', 'M', 'L', 'XL', 'XXL'])[1 + k.b + k.shift % 3]
            WHEN v.options = 'shoes' THEN o.colours[1 + (k.a + k.shift) % 8] || ' / EU ' || (36 + k.b * 2 + k.shift)
            WHEN v.options = 'device' THEN o.colours[1 + (k.a + k.shift) % 8] || ' / ' || (ARRAY['64GB', '128GB', '256GB', '512GB', '1TB'])[1 + k.b + k.shift % 3]
            WHEN v.options = 'pack' THEN (ARRAY['Single', 'Pack of 2', 'Pack of 3', 'Pack of 6', 'Pack of 12', 'Carton of 24'])[v.v_no]
            WHEN v.options = 'size' THEN (ARRAY['Small', 'Medium', 'Large', 'Extra Large', 'Jumbo', 'Family Size'])[v.v_no]
            WHEN v.options = 'shade' THEN (ARRAY['01 Natural', '02 Ivory', '03 Rose', '04 Coral', '05 Berry', '06 Nude', '07 Honey', '08 Mocha'])[1 + (v.v_no - 1 + k.shift) % 8]
            ELSE o.colours[1 + (v.v_no - 1 + k.shift) % 8] END,
       v.original_price, v.price, v.is_active, v.created_at, GREATEST(v.created_at, v.changed_at)
FROM seed.variants AS v
JOIN seed.products AS p USING (product_id)
CROSS JOIN (SELECT ARRAY['Black', 'White', 'Navy', 'Grey', 'Beige', 'Pink', 'Green', 'Maroon'] AS colours) AS o
CROSS JOIN LATERAL (SELECT (v.v_no - 1) / 3 AS a, (v.v_no - 1) % 3 AS b, (v.product_id % 7)::INT AS shift) AS k
ORDER BY v.variant_id;

-- The first price of every variant, and the one change some of them had. A
-- change on the day of a platform campaign was made for it.
INSERT INTO product_price_history (price_change_id, variant_id, old_price, new_price, reason, changed_at)
SELECT ROW_NUMBER() OVER (ORDER BY h.changed_at, h.variant_id), h.variant_id, h.old_price, h.new_price, h.reason, h.changed_at
FROM (
  SELECT v.variant_id, NULL::NUMERIC AS old_price, COALESCE(v.old_price, v.price) AS new_price, 'initial' AS reason, v.created_at AS changed_at FROM seed.variants AS v
  UNION ALL
  SELECT v.variant_id, v.old_price, v.price,
         CASE WHEN d.campaign_type IS NOT NULL THEN 'campaign' WHEN seed.h(v.variant_id, 15) < 0.25 THEN 'shop_promotion' ELSE 'seller_update' END, v.changed_at
  FROM seed.variants AS v
  JOIN (SELECT market_code, MIN(day_start) AS day0 FROM seed.days GROUP BY market_code) AS d0 USING (market_code)
  LEFT JOIN seed.days AS d ON d.market_code = v.market_code AND d.day_no = FLOOR(EXTRACT(EPOCH FROM v.changed_at - d0.day0) / 86400)::INT
  WHERE v.changed_at IS NOT NULL
) AS h;

INSERT INTO product_status_history (status_change_id, product_id, from_status, to_status, reason, changed_by, changed_at)
SELECT ROW_NUMBER() OVER (ORDER BY h.changed_at, h.product_id, h.step), h.product_id, h.from_status, h.to_status, h.reason, h.changed_by, h.changed_at
FROM (
  SELECT product_id, 1 AS step, NULL AS from_status, CASE WHEN kind = 'draft' THEN 'draft' ELSE 'pending_review' END AS to_status, NULL AS reason, 'seller' AS changed_by, created_at AS changed_at
  FROM seed.products
  UNION ALL
  SELECT product_id, 2, 'pending_review', 'active', 'review_passed', CASE WHEN product_id % 10 < 7 THEN 'platform_staff' ELSE 'system' END, listed_at
  FROM seed.products WHERE listed_at IS NOT NULL
  UNION ALL
  SELECT product_id, 3, 'active', status,
         CASE WHEN kind = 'banned' THEN (ARRAY['prohibited_item', 'counterfeit', 'wrong_category'])[1 + product_id % 3]
              WHEN kind = 'delisted' THEN (ARRAY['seller_request', 'seller_request', 'out_of_stock'])[1 + product_id % 3] ELSE 'shop_closed' END,
         CASE WHEN kind = 'banned' THEN 'platform_staff' WHEN kind = 'delisted' AND product_id % 3 < 2 THEN 'seller' ELSE 'system' END, ended_at
  FROM seed.products WHERE ended_at IS NOT NULL
) AS h;

INSERT INTO shop_promotions (shop_promotion_id, shop_id, promotion_type, name, starts_at, ends_at, status, created_at, updated_at)
SELECT pr.shop_promotion_id, pr.shop_id, pr.promotion_type,
       CASE pr.promotion_type WHEN 'discount' THEN (ARRAY['Shop Sale', 'Weekend Deal', 'Clearance', 'New Arrival Promo', 'Flash Deal'])[1 + pr.shop_promotion_id % 5]
                              WHEN 'bundle_deal' THEN (ARRAY['Buy 2 Save More', 'Bundle and Save', 'Mix and Match'])[1 + pr.shop_promotion_id % 3]
                              ELSE (ARRAY['Add-on Deal', 'Top Up and Save'])[1 + pr.shop_promotion_id % 2] END || ' ' || TO_CHAR(pr.starts_at, 'DD Mon'),
       pr.starts_at, pr.ends_at,
       CASE WHEN pr.is_cancelled THEN 'cancelled' WHEN pr.ends_at <= p.seeded_at THEN 'ended' WHEN pr.starts_at <= p.seeded_at THEN 'ongoing' ELSE 'upcoming' END,
       pr.created_at, LEAST(p.seeded_at, CASE WHEN pr.is_cancelled THEN pr.created_at + INTERVAL '1 hour' WHEN pr.ends_at <= p.seeded_at THEN pr.ends_at ELSE GREATEST(pr.created_at, pr.starts_at) END)
FROM seed.promos AS pr CROSS JOIN seed.params AS p
ORDER BY pr.shop_promotion_id;

INSERT INTO shop_promotion_items (shop_promotion_item_id, shop_promotion_id, variant_id, promotion_price, purchase_limit, created_at)
SELECT shop_promotion_item_id, shop_promotion_id, variant_id, promotion_price, purchase_limit, created_at FROM seed.promo_items ORDER BY shop_promotion_item_id;

-- A stream's audience grows with the size of the shop.
INSERT INTO live_sessions (live_session_id, shop_id, title, started_at, ended_at, peak_viewers, total_viewers, likes, comments, created_at, updated_at)
SELECT l.live_session_id, l.shop_id,
       (ARRAY['Live deals tonight', 'New arrivals live', 'Flash sale live', 'Ask us anything', 'Unboxing and deals', 'Weekend live sale'])[1 + l.live_session_id % 6],
       l.started_at, CASE WHEN l.ended_at <= p.seeded_at THEN l.ended_at END, (x.viewers * (0.15 + 0.2 * l.u_viewers))::INT, x.viewers,
       (x.viewers * (0.5 + 4 * l.u_viewers))::INT, (x.viewers * (0.05 + 0.3 * l.u_viewers))::INT,
       l.started_at - INTERVAL '1 hour' * (20 + 50 * l.u_viewers), LEAST(l.ended_at, p.seeded_at)
FROM seed.live_sessions AS l CROSS JOIN seed.params AS p
CROSS JOIN LATERAL (SELECT (20 + 4000 * POWER(l.u_viewers, 3) * (1.2 - l.f) * CASE WHEN l.shop_type = 'standard' THEN 1 ELSE 3 END)::INT AS viewers) AS x
ORDER BY l.live_session_id;

-- campaign_products: a product that sold at a campaign price was enrolled in
-- the campaign with that price. Beside those, each campaign has offers that
-- did not sell or that the platform turned down, and the campaigns still to
-- come have offers waiting.
CREATE UNLOGGED TABLE seed.campaign_offers AS
SELECT i.campaign_id, i.variant_id, MIN(i.unit_price) AS campaign_price, SUM(i.quantity)::INT AS units, 'approved' AS status
FROM seed.items AS i WHERE i.campaign_id IS NOT NULL
GROUP BY i.campaign_id, i.variant_id;

INSERT INTO seed.campaign_offers
SELECT DISTINCT ON (k.campaign_id, v.variant_id) k.campaign_id, v.variant_id,
       seed.price_point(v.lowest_price::FLOAT8 * (0.90 - 0.35 * seed.h(v.product_id * 31 + 7, k.campaign_id::INT)), v.currency_code), 0,
       CASE WHEN k.starts_at > p.seeded_at THEN CASE WHEN x.u_status < 0.35 THEN 'pending' ELSE 'approved' END
            WHEN x.u_status < 0.6 THEN 'rejected' ELSE 'approved' END
FROM seed.campaigns AS k
CROSS JOIN seed.params AS p
CROSS JOIN (SELECT MAX(variant_id) AS n_variants FROM seed.variants) AS n
CROSS JOIN LATERAL GENERATE_SERIES(1, (GREATEST(10, ROUND(200 * p.scale)) * CASE WHEN k.starts_at > p.seeded_at THEN 6 ELSE 1 END)::INT) AS g
CROSS JOIN LATERAL (SELECT 1 + FLOOR(RANDOM() * n.n_variants)::BIGINT AS variant_id, RANDOM() AS u_status WHERE g > 0) AS x
JOIN seed.variants AS v ON v.variant_id = x.variant_id AND v.market_code = k.market_code
JOIN seed.products AS pr ON pr.product_id = v.product_id AND pr.kind = 'evergreen' AND pr.status = 'active'
WHERE k.starts_at > pr.listed_at + INTERVAL '15 days'
  AND NOT EXISTS (SELECT 1 FROM seed.campaign_offers AS s WHERE s.campaign_id = k.campaign_id AND s.variant_id = v.variant_id);

INSERT INTO campaign_products (campaign_product_id, campaign_id, variant_id, campaign_price, campaign_stock, status, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY x.created_at, o.campaign_id, o.variant_id), o.campaign_id, o.variant_id, o.campaign_price,
       GREATEST(5, CEIL(o.units * (1.2 + 2 * seed.h(o.variant_id, o.campaign_id::INT))))::INT + (seed.h(o.variant_id, 16) * 40)::INT, o.status,
       x.created_at, CASE WHEN o.status = 'pending' THEN x.created_at ELSE x.created_at + INTERVAL '1 hour' * (2 + 40 * seed.h(o.variant_id, 17)) END
FROM seed.campaign_offers AS o
JOIN seed.campaigns AS k USING (campaign_id)
JOIN seed.variants AS v USING (variant_id)
CROSS JOIN seed.params AS p
-- Enrolled two to fourteen days ahead, after the variant existed, and not in the future.
CROSS JOIN LATERAL (SELECT LEAST(p.seeded_at - INTERVAL '1 hour', GREATEST(v.created_at + INTERVAL '1 hour', k.starts_at - INTERVAL '1 hour' * (48 + 288 * seed.h(o.variant_id, k.campaign_id::INT + 3)))) AS created_at) AS x;

-- A shop's status history: opened, verified, and for some a holiday, a
-- suspension or the end.
INSERT INTO shop_status_history (status_change_id, shop_id, from_status, to_status, reason, changed_by, changed_at)
SELECT ROW_NUMBER() OVER (ORDER BY h.changed_at, h.shop_id, h.step), h.shop_id, h.from_status, h.to_status, h.reason, h.changed_by, h.changed_at
FROM (
  SELECT shop_id, 1 AS step, NULL AS from_status, 'pending_review' AS to_status, NULL AS reason, 'seller' AS changed_by, joined_at AS changed_at FROM seed.shops
  UNION ALL
  SELECT shop_id, 2, 'pending_review', 'active', 'documents_verified', 'platform_staff', verified_at FROM seed.shops WHERE status <> 'pending_review'
  UNION ALL
  SELECT shop_id, 3, 'active', status,
         CASE status WHEN 'on_holiday' THEN 'seller_request' WHEN 'suspended' THEN (ARRAY['too_many_penalty_points', 'counterfeit_goods', 'too_many_penalty_points'])[1 + shop_id % 3]
                     ELSE (ARRAY['seller_request', 'seller_request', 'inactive_shop', 'policy_violation'])[1 + shop_id % 4] END,
         CASE WHEN status = 'on_holiday' OR (status = 'closed' AND shop_id % 4 < 2) THEN 'seller' WHEN status = 'closed' AND shop_id % 4 = 2 THEN 'system' ELSE 'platform_staff' END,
         ended_at
  FROM seed.shops WHERE ended_at IS NOT NULL
) AS h;

-- The owner, and for larger shops a few people more, each with an account of
-- their own in the same market.
INSERT INTO shop_staff (shop_staff_id, shop_id, user_id, role, is_active, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY t.created_at, t.shop_id, t.user_id), t.shop_id, t.user_id, t.role, t.is_active, t.created_at, t.created_at
FROM (
  SELECT shop_id, owner_user_id AS user_id, 'owner' AS role, TRUE AS is_active, joined_at AS created_at FROM seed.shops
  UNION ALL
  SELECT s.shop_id, u.user_id, (ARRAY['manager', 'customer_service', 'warehouse', 'marketing', 'customer_service', 'warehouse'])[n],
         seed.h(s.shop_id, n) > 0.08, GREATEST(s.joined_at, u.created_at) + INTERVAL '1 hour' * (24 + 4000 * seed.h(s.shop_id, n + 10)) * LEAST(1, EXTRACT(EPOCH FROM p.seeded_at - GREATEST(s.joined_at, u.created_at)) / 86400 / 200)
  FROM seed.shops AS s CROSS JOIN seed.params AS p
  CROSS JOIN LATERAL GENERATE_SERIES(1, CASE s.shop_type WHEN 'mall' THEN 3 + (s.shop_id % 4)::INT WHEN 'preferred' THEN 1 + (s.shop_id % 3)::INT ELSE (s.shop_id % 5 = 0)::INT END) AS n
  -- Accounts a few hundred ids from the owner's, which keeps them in the owner's market.
  JOIN seed.users AS u ON u.user_id = CASE WHEN s.owner_user_id + 100 * n <= p.n_users THEN s.owner_user_id + 100 * n ELSE s.owner_user_id - 100 * n END
  WHERE s.status <> 'pending_review'
) AS t;
