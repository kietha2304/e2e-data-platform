-- Seed data: 1,000 customers, 200 products, 5,000 orders over the last 90 days.
-- setseed makes the generated values repeatable.
SELECT setseed(0.42);

INSERT INTO countries (country_code, name, region) VALUES
  ('VN', 'Vietnam',        'APAC'),
  ('SG', 'Singapore',      'APAC'),
  ('JP', 'Japan',          'APAC'),
  ('AU', 'Australia',      'APAC'),
  ('US', 'United States',  'AMER'),
  ('DE', 'Germany',        'EMEA'),
  ('GB', 'United Kingdom', 'EMEA'),
  ('FR', 'France',         'EMEA');

INSERT INTO customers (email, full_name, country_code, segment, created_at, updated_at)
SELECT
  'customer' || n || '@example.com',
  (ARRAY['Alex','Sam','Jordan','Taylor','Morgan','Casey','Riley','Jamie','Avery','Quinn'])[1 + (n % 10)]
    || ' ' ||
  (ARRAY['Nguyen','Tran','Le','Pham','Smith','Garcia','Kim','Tanaka','Muller','Rossi'])[1 + ((n / 10) % 10)],
  (ARRAY['VN','US','SG','JP','DE','GB','AU','FR'])[1 + floor(random() * 8)::int],
  CASE WHEN random() < 0.2 THEN 'business' ELSE 'consumer' END,
  ts, ts
-- The timestamp is drawn in a subquery so that each row gets its own value and
-- both columns share it.
FROM (
  SELECT n, now() - (random() * interval '365 days') - interval '90 days' AS ts
  FROM generate_series(1, 1000) AS n
) AS t;

INSERT INTO products (sku, name, category, unit_price, created_at, updated_at)
SELECT
  'SKU-' || lpad(n::text, 5, '0'),
  category || ' item ' || n,
  category,
  round((5 + random() * 495)::numeric, 2),
  now() - interval '400 days',
  now() - interval '400 days'
FROM generate_series(1, 200) AS n,
     LATERAL (SELECT (ARRAY['Electronics','Home','Fashion','Books','Sports','Beauty'])[1 + (n % 6)] AS category) AS c;

INSERT INTO orders (customer_id, status, ordered_at, created_at, updated_at)
SELECT
  1 + floor(random() * 1000)::bigint,
  (ARRAY['pending','paid','paid','shipped','delivered','delivered','delivered','cancelled'])[1 + floor(random() * 8)::int],
  ts, ts, ts
FROM (
  SELECT n, now() - (random() * interval '90 days') AS ts
  FROM generate_series(1, 5000) AS n
) AS t;

-- One to four items per order.
INSERT INTO order_items (order_id, product_id, quantity, unit_price, created_at, updated_at)
SELECT o.order_id, p.product_id, 1 + ((o.order_id + item_no) % 3)::int, p.unit_price, o.created_at, o.created_at
FROM orders AS o
CROSS JOIN LATERAL generate_series(1, 1 + (o.order_id % 4)::int) AS item_no
JOIN products AS p ON p.product_id = 1 + ((o.order_id * 31 + item_no * 17) % 200);

UPDATE orders AS o
SET total_amount = t.total, updated_at = o.created_at
FROM (SELECT order_id, sum(quantity * unit_price) AS total FROM order_items GROUP BY order_id) AS t
WHERE t.order_id = o.order_id;

-- Every order that got past 'pending' has a payment.
INSERT INTO payments (order_id, method, amount, status, paid_at, created_at, updated_at)
SELECT
  o.order_id,
  (ARRAY['card','card','bank_transfer','wallet','cash_on_delivery'])[1 + floor(random() * 5)::int],
  o.total_amount,
  CASE o.status WHEN 'cancelled' THEN 'refunded' ELSE 'captured' END,
  o.ordered_at + interval '5 minutes',
  o.ordered_at + interval '5 minutes',
  o.ordered_at + interval '5 minutes'
FROM orders AS o
WHERE o.status <> 'pending';

-- The UPDATE above fired the trigger; restore updated_at so history looks natural.
ALTER TABLE orders DISABLE TRIGGER orders_set_updated_at;
UPDATE orders SET updated_at = created_at;
ALTER TABLE orders ENABLE TRIGGER orders_set_updated_at;

ANALYZE;
