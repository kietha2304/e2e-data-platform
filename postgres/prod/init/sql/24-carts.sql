-- carts and cart_items of the last 30 days. Older carts are purged, as the
-- application would, which leaves older checkouts without their cart.
-- Runs beside 20-lifecycle.sql.

CREATE UNLOGGED TABLE seed.carts AS
SELECT ROW_NUMBER() OVER (ORDER BY c.created_at, c.user_id) AS cart_id, c.*
FROM (
  -- The cart behind each recent checkout that was not a buy-now purchase.
  SELECT c.checkout_id, c.user_id, c.market_code, c.platform, 'checked_out' AS status,
         GREATEST(u.created_at + INTERVAL '30 seconds', c.ordered_at - INTERVAL '1 second' * (120 + 170000 * POWER(c.u_address, 4))) AS created_at,
         c.ordered_at AS updated_at, NULL::INT AS n_items
  FROM seed.checkouts AS c JOIN seed.users AS u USING (user_id) CROSS JOIN seed.params AS p
  WHERE c.from_cart AND c.ordered_at > p.seeded_at - INTERVAL '30 days'
  UNION ALL
  -- Carts that were filled and left: one for every two checkouts. A cart is abandoned after a week without activity.
  SELECT NULL, x.user_id, x.market_code, x.platform, CASE WHEN x.updated_at > x.seeded_at - INTERVAL '7 days' THEN 'active' ELSE 'abandoned' END,
         x.created_at, x.updated_at, x.n_items
  FROM (
    SELECT 100 * FLOOR(r.u_user * d.n_users_before / 100)::BIGINT + m.slots[1 + FLOOR(r.u_slot * m.share)::INT] AS user_id, d.market_code, p.seeded_at,
           CASE WHEN r.u_platform < m.ios_share THEN 'ios' WHEN r.u_platform < m.ios_share + 0.13 THEN 'web' ELSE 'android' END AS platform,
           d.day_start + INTERVAL '1 second' * (86400 * d.day_fraction * seed.time_of_day(r.u_time)) AS created_at,
           LEAST(p.seeded_at, d.day_start + INTERVAL '1 second' * (86400 * d.day_fraction * seed.time_of_day(r.u_time) + 60 + 200000 * POWER(r.u_later, 4))) AS updated_at,
           1 + FLOOR(POWER(r.u_items, 1.6) * 4)::INT AS n_items
    FROM seed.days AS d JOIN seed.markets AS m USING (market_code) CROSS JOIN seed.params AS p
    CROSS JOIN LATERAL (
      SELECT RANDOM() AS u_user, RANDOM() AS u_slot, RANDOM() AS u_platform, RANDOM() AS u_time, RANDOM() AS u_later, RANDOM() AS u_items
      FROM GENERATE_SERIES(1, ROUND(0.5 * d.n_checkouts)::INT)
    ) AS r
    WHERE d.day_no >= 336
  ) AS x
) AS c;
ANALYZE seed.carts;

INSERT INTO carts (cart_id, user_id, platform, status, created_at, updated_at)
SELECT cart_id, user_id, platform, status, created_at, updated_at FROM seed.carts ORDER BY cart_id;

INSERT INTO cart_items (cart_item_id, cart_id, variant_id, quantity, unit_price, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY l.cart_id, l.variant_id), l.cart_id, l.variant_id, l.quantity, l.unit_price, l.created_at, l.updated_at
FROM (
  -- A checked-out cart held what was ordered; two lines of the same variant in different orders cannot happen, as a variant belongs to one shop.
  SELECT c.cart_id, i.variant_id, i.quantity, i.unit_price, c.created_at, c.updated_at
  FROM seed.carts AS c JOIN seed.orders_placed AS o USING (checkout_id) JOIN seed.items AS i USING (order_id)
  UNION ALL
  -- A cart that was left holds one to four variants from shops of the user's market, picked as order lines are.
  SELECT DISTINCT ON (c.cart_id, v.variant_id) c.cart_id, v.variant_id, 1 + FLOOR(POWER(x.u_quantity, 3) * 3)::INT, v.price, c.created_at, c.created_at
  FROM seed.carts AS c
  JOIN (SELECT market_code, MAX(n_selling) AS n_selling FROM seed.shops GROUP BY market_code) AS n USING (market_code)
  CROSS JOIN LATERAL GENERATE_SERIES(1, c.n_items) AS g
  CROSS JOIN LATERAL (SELECT RANDOM() AS u_shop, RANDOM() AS u_product, RANDOM() AS u_variant, RANDOM() AS u_quantity WHERE g > 0) AS x
  -- Blocks 0 and 1 of every three blocks of four ranks are the shops that are always open (see 13-accounts.sql).
  CROSS JOIN LATERAL (SELECT FLOOR(n.n_selling * POWER(x.u_shop, 3))::INT AS r) AS k
  JOIN seed.shops AS s ON s.market_code = c.market_code AND s.rank_no = CASE WHEN (k.r / 4) % 3 = 2 THEN k.r - 4 ELSE k.r END
  CROSS JOIN LATERAL (SELECT FLOOR(s.n_products * POWER(x.u_product, 2.4))::INT AS pos) AS q
  JOIN seed.products AS p ON p.product_id = s.first_product_id + CASE WHEN q.pos % 4 = 3 THEN q.pos - 1 ELSE q.pos END
  JOIN seed.variants AS v ON v.variant_id = p.first_variant_id + FLOOR(p.n_variants * POWER(x.u_variant, 1.6))::INT
  WHERE c.checkout_id IS NULL
) AS l;
