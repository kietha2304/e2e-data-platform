-- Catalogue and marketing: products, their price history, promotions.

INSERT INTO products (product_id, sku, name, category_id, brand_id, supplier_id, unit_price, unit_cost, is_active, created_at, updated_at)
SELECT g.n,
       'SKU-' || LPAD(g.n::TEXT, 6, '0'),
       b.name || ' '
         || (ARRAY['Classic', 'Premium', 'Compact', 'Essential', 'Pro', 'Eco', 'Deluxe', 'Ultra', 'Smart', 'Everyday',
                   'Signature', 'Lite', 'Max', 'Heritage', 'Studio', 'Active'])[1 + FLOOR(g.u_adjective * 16)::INT]
         || ' ' || c.noun || ' ' || (100 + (g.n * 7) % 900),
       c.category_id,
       g.brand_id,
       -- A brand is always bought from the same supplier.
       1 + (g.brand_id * 7) % g.n_suppliers,
       x.price,
       ROUND((x.price * c.cost_ratio * (0.88 + 0.24 * g.u_cost))::NUMERIC, 2),
       g.u_active > 0.04,
       g.created_at, g.created_at
FROM (
  SELECT n, p.n_suppliers,
         1 + FLOOR(RANDOM() * p.n_brands)::INT AS brand_id,
         RANDOM() AS u_adjective, RANDOM() AS u_cost, RANDOM() AS u_active,
         RANDOM_NORMAL(0, 0.55) AS z,
         p.today - INTERVAL '365 days' - RANDOM() * INTERVAL '1095 days' AS created_at
  FROM seed.params AS p, GENERATE_SERIES(1, p.n_products) AS n
) AS g
JOIN seed.leaf_categories AS c ON c.category_id = 13 + (g.n - 1) % 144
JOIN brands AS b ON b.brand_id = g.brand_id
-- Log-normal around the department's typical price, ending in .99.
CROSS JOIN LATERAL (SELECT (FLOOR(GREATEST(2.0, c.price_mid * EXP(g.z))) + 0.99)::NUMERIC(12, 2) AS price) AS x
ORDER BY g.n;

-- One to five price changes per product. Each change multiplies the price by a
-- factor, and the chain is built backwards so that it ends at today's price.
INSERT INTO product_price_history (price_change_id, product_id, old_price, new_price, changed_at)
SELECT ROW_NUMBER() OVER (ORDER BY changed_at, product_id),
       product_id,
       ROUND((price_after / factor)::NUMERIC, 2),
       ROUND(price_after::NUMERIC, 2),
       changed_at
FROM (
  SELECT product_id, factor, changed_at,
         unit_price / COALESCE(EXP(SUM(LN(factor)) OVER later_changes), 1) AS price_after
  FROM (
    SELECT p.product_id, p.unit_price::FLOAT8 AS unit_price, k,
           0.88 + 0.24 * RANDOM() AS factor,
           p.created_at + (s.seeded_at - p.created_at) * ((k - 0.8 * RANDOM()) / p.n_changes) AS changed_at
    FROM (SELECT product_id, unit_price, created_at, 1 + FLOOR(RANDOM() * 5)::INT AS n_changes FROM products) AS p
    CROSS JOIN seed.params AS s
    CROSS JOIN LATERAL GENERATE_SERIES(1, p.n_changes) AS k
  ) AS changes
  WINDOW later_changes AS (PARTITION BY product_id ORDER BY k DESC ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING)
) AS chain;

UPDATE products AS p
SET updated_at = h.last_change
FROM (SELECT product_id, MAX(changed_at) AS last_change FROM product_price_history GROUP BY product_id) AS h
WHERE h.product_id = p.product_id;

-- Promotions start anywhere from just before the seeded year to two weeks from
-- now, and run for 3 to 30 days.
INSERT INTO promotions (promotion_id, code, description, discount_type, discount_value, min_order_amount,
                        starts_on, ends_on, is_active, created_at, updated_at)
SELECT n,
       CASE discount_type WHEN 'percent' THEN 'SAVE' || discount_value::INT
                          WHEN 'fixed_amount' THEN 'TAKE' || discount_value::INT
                          ELSE 'SHIPFREE' END || '-' || LPAD(n::TEXT, 3, '0'),
       CASE discount_type WHEN 'percent' THEN discount_value::INT || '% off the goods'
                          WHEN 'fixed_amount' THEN '$' || discount_value::INT || ' off orders of $' || min_order_amount::INT || ' or more'
                          ELSE 'Free shipping on orders of $' || min_order_amount::INT || ' or more' END,
       discount_type, discount_value, min_order_amount,
       starts_on, starts_on + duration_days,
       u_active > 0.05,
       starts_on - INTERVAL '7 days', starts_on - INTERVAL '7 days'
FROM (
  SELECT n, starts_on, duration_days, u_active,
         CASE WHEN u_type < 0.60 THEN 'percent' WHEN u_type < 0.85 THEN 'fixed_amount' ELSE 'free_shipping' END AS discount_type,
         CASE WHEN u_type < 0.60 THEN (ARRAY[5, 10, 10, 15, 20, 25])[1 + FLOOR(u_value * 6)::INT]
              WHEN u_type < 0.85 THEN (ARRAY[5, 10, 20])[1 + FLOOR(u_value * 3)::INT]
              ELSE 0 END::NUMERIC AS discount_value,
         CASE WHEN u_type < 0.60 THEN 0
              WHEN u_type < 0.85 THEN (ARRAY[40, 75, 150])[1 + FLOOR(u_value * 3)::INT]
              ELSE 25 END::NUMERIC AS min_order_amount
  FROM (
    SELECT n, RANDOM() AS u_type, RANDOM() AS u_value, RANDOM() AS u_active,
           (p.today - INTERVAL '380 days' + RANDOM() * INTERVAL '395 days')::DATE AS starts_on,
           3 + FLOOR(RANDOM() * 28)::INT AS duration_days
    FROM seed.params AS p, GENERATE_SERIES(1, p.n_promotions) AS n
  ) AS draws
) AS promo
ORDER BY n;
