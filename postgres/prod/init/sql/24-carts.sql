-- carts and cart_items of the last 30 days. Older carts are purged, as the
-- application would. About seven carts in ten never become an order.

CREATE UNLOGGED TABLE seed.carts AS
SELECT ROW_NUMBER() OVER (ORDER BY created_at) AS cart_id, *
FROM (
  -- The cart behind each recent order placed on the web or in the app.
  SELECT o.customer_id, 'converted' AS status, o.channel, o.order_id,
         o.ordered_at - INTERVAL '1 minute' * (3 + 90 * o.u_split * o.u_split) AS created_at,
         o.ordered_at AS updated_at, NULL::INT AS n_items
  FROM seed.orders AS o CROSS JOIN seed.params AS p
  WHERE o.ordered_at > p.seeded_at - INTERVAL '30 days' AND o.channel <> 'marketplace'
  UNION ALL
  -- Carts that were filled and left. Those of the last day may still be open.
  SELECT c.customer_id,
         CASE WHEN c.created_at > c.seeded_at - INTERVAL '1 day' AND c.u_open < 0.7 THEN 'open' ELSE 'abandoned' END,
         CASE WHEN c.u_channel < 0.6 THEN 'web' ELSE 'mobile_app' END,
         NULL,
         c.created_at,
         LEAST(c.seeded_at, c.created_at + INTERVAL '1 minute' * (1 + 40 * c.u_open)),
         1 + FLOOR(POWER(c.u_items, 1.6) * 4)::INT
  FROM (
    SELECT 1 + FLOOR(RANDOM() * d.n_customers_so_far)::BIGINT AS customer_id,
           d.day_start + RANDOM() * d.day_fraction * INTERVAL '1 day' AS created_at,
           RANDOM() AS u_open, RANDOM() AS u_channel, RANDOM() AS u_items, p.seeded_at
    FROM seed.days AS d CROSS JOIN seed.params AS p
    CROSS JOIN LATERAL GENERATE_SERIES(1, ROUND(2.1 * d.n_orders)::INT)
    WHERE d.day_no >= 336
  ) AS c
) AS carts;

INSERT INTO carts (cart_id, customer_id, status, channel, order_id, created_at, updated_at)
SELECT cart_id, customer_id, status, channel, order_id, created_at, updated_at
FROM seed.carts
ORDER BY cart_id;

INSERT INTO cart_items (cart_item_id, cart_id, product_id, quantity, unit_price, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY cart_id, line_no), cart_id, product_id, quantity, unit_price, created_at, created_at
FROM (
  -- A converted cart held what was ordered.
  SELECT c.cart_id, i.line_no, i.product_id, i.quantity, i.unit_price, c.created_at
  FROM seed.carts AS c JOIN seed.items AS i USING (order_id)
  UNION ALL
  SELECT l.cart_id, l.line_no, l.product_id, l.quantity, pr.unit_price, l.created_at
  FROM (
    SELECT DISTINCT ON (cart_id, product_id) *
    FROM (
      SELECT c.cart_id, c.created_at, g.line_no,
             1 + ((1 + FLOOR(p.n_products * POWER(RANDOM(), 2.2))::BIGINT) * 7919) % p.n_products AS product_id,
             1 + FLOOR(POWER(RANDOM(), 3) * 3)::INT AS quantity
      FROM seed.carts AS c CROSS JOIN seed.params AS p
      CROSS JOIN LATERAL GENERATE_SERIES(1, c.n_items) AS g(line_no)
      WHERE c.order_id IS NULL
    ) AS drawn
    ORDER BY cart_id, product_id, line_no
  ) AS l
  JOIN products AS pr USING (product_id)
) AS lines;
