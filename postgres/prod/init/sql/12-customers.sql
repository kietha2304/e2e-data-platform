-- The calendar of the seeded year, and the customers.

-- One row per day: the 365 days before today, and today so far. Volume doubles
-- over the year, follows a weekly pattern and peaks around late November,
-- mid December and a summer sale. Orders and sign-ups both follow it.
CREATE UNLOGGED TABLE seed.days AS
WITH calendar AS (
  SELECT g AS day_no,
         p.today - (365 - g) * INTERVAL '1 day' AS day_start,
         CASE WHEN g = 365 THEN EXTRACT(EPOCH FROM p.seeded_at - p.today) / 86400.0 ELSE 1 END AS day_fraction
  FROM seed.params AS p, GENERATE_SERIES(0, 365) AS g
), weighted AS (
  SELECT *,
         (1 + 1.1 * day_no / 365.0)
           * (ARRAY[1.15, 1.00, 0.97, 0.98, 1.02, 1.08, 1.18])[1 + EXTRACT(DOW FROM day_start)::INT]
           * CASE WHEN TO_CHAR(day_start, 'MMDD') BETWEEN '1124' AND '1202' THEN 1.9
                  WHEN TO_CHAR(day_start, 'MMDD') BETWEEN '1208' AND '1220' THEN 1.35
                  WHEN TO_CHAR(day_start, 'MMDD') BETWEEN '0710' AND '0716' THEN 1.3
                  WHEN TO_CHAR(day_start, 'MMDD') IN ('1225', '0101') THEN 0.5
                  ELSE 1 END
           * day_fraction AS weight
  FROM calendar
), sized AS (
  SELECT w.day_no, w.day_start, w.day_fraction,
         ROUND(p.n_orders * w.weight / SUM(w.weight) OVER ())::INT AS n_orders,
         -- 35% of customers signed up before the seeded year; the rest during it.
         ROUND(p.n_customers * 0.65 * w.weight / SUM(w.weight) OVER ())::INT AS n_signups,
         ROUND(p.n_customers * 0.35)::INT AS n_earlier_customers
  FROM weighted AS w, seed.params AS p
)
SELECT *,
       -- Customers that exist by the end of the day: who can place an order on it.
       n_earlier_customers + SUM(n_signups) OVER (ORDER BY day_no) AS n_customers_so_far,
       -- Promotions running on the day.
       (SELECT ARRAY_AGG(promotion_id ORDER BY promotion_id) FROM promotions AS pm
        WHERE pm.is_active AND sized.day_start::DATE BETWEEN pm.starts_on AND pm.ends_on) AS promotion_ids
FROM sized;

-- customer_id follows sign-up time, so the customers that exist on a given day
-- are exactly ids 1 to n_customers_so_far.
INSERT INTO customers (customer_id, email, full_name, phone, country_code, segment, signup_channel,
                       marketing_opt_in, is_active, created_at, updated_at)
SELECT d.customer_id,
       LOWER(d.first_name) || '.' || LOWER(REGEXP_REPLACE(d.last_name, '[^A-Za-z]', '', 'g')) || d.customer_id
         || '@example.' || (ARRAY['com', 'org', 'net'])[1 + FLOOR(d.u_domain * 3)::INT],
       d.first_name || ' ' || d.last_name,
       CASE WHEN d.u_phone < 0.8 THEN c.dial || ' 555 ' || LPAD(FLOOR(d.u_phone * 12500000)::TEXT, 7, '0') END,
       d.country_code,
       CASE WHEN d.u_segment < 0.12 THEN 'business' ELSE 'consumer' END,
       CASE WHEN d.u_channel < 0.38 THEN 'organic' WHEN d.u_channel < 0.62 THEN 'paid_search'
            WHEN d.u_channel < 0.80 THEN 'social' WHEN d.u_channel < 0.91 THEN 'referral' ELSE 'email' END,
       d.u_opt_in < 0.55,
       d.u_active > 0.03,
       d.created_at,
       -- Some customers have edited their profile since.
       CASE WHEN d.u_edited < 0.15 THEN d.created_at + (d.seeded_at - d.created_at) * d.u_edit_when ELSE d.created_at END
FROM (
  SELECT numbered.customer_id, numbered.created_at, p.seeded_at,
         (ARRAY['Alex', 'Sam', 'Jordan', 'Taylor', 'Morgan', 'Casey', 'Riley', 'Jamie', 'Avery', 'Quinn',
                'Emma', 'Liam', 'Olivia', 'Noah', 'Mia', 'Lucas', 'Sofia', 'Ethan', 'Hana', 'Kenji',
                'Minh', 'Linh', 'Anh', 'Priya', 'Arjun', 'Mei', 'Wei', 'Lars', 'Ingrid', 'Mateo',
                'Camila', 'Pierre', 'Chloe', 'Hans', 'Greta', 'Luca', 'Giulia', 'Omar', 'Layla', 'Thabo'])[1 + FLOOR(RANDOM() * 40)::INT] AS first_name,
         (ARRAY['Nguyen', 'Tran', 'Le', 'Pham', 'Smith', 'Johnson', 'Brown', 'Garcia', 'Martinez', 'Kim',
                'Park', 'Lee', 'Tanaka', 'Sato', 'Suzuki', 'Muller', 'Schmidt', 'Fischer', 'Rossi', 'Bianchi',
                'Dubois', 'Martin', 'Bernard', 'Jansen', 'de Vries', 'Andersson', 'Nowak', 'Kowalski', 'Silva', 'Santos',
                'Singh', 'Patel', 'Sharma', 'Wilson', 'Taylor', 'O''Brien', 'Murphy', 'Khan', 'Ali', 'Dlamini'])[1 + FLOOR(RANDOM() * 40)::INT] AS last_name,
         k.country_slots[1 + FLOOR(RANDOM() * 100)::INT] AS country_code,
         RANDOM() AS u_domain, RANDOM() AS u_phone, RANDOM() AS u_segment, RANDOM() AS u_channel,
         RANDOM() AS u_opt_in, RANDOM() AS u_active, RANDOM() AS u_edited, RANDOM() AS u_edit_when
  FROM (
    SELECT ROW_NUMBER() OVER (ORDER BY created_at) AS customer_id, created_at
    FROM (
      -- Signed up in the two years before the seeded one.
      SELECT (p.today - INTERVAL '365 days') - INTERVAL '730 days' * RANDOM() AS created_at
      FROM seed.params AS p, GENERATE_SERIES(1, ROUND(p.n_customers * 0.35)::INT)
      UNION ALL
      -- Signed up during the seeded year.
      SELECT d.day_start + RANDOM() * d.day_fraction * INTERVAL '1 day'
      FROM seed.days AS d CROSS JOIN LATERAL GENERATE_SERIES(1, d.n_signups)
    ) AS signups
  ) AS numbered, seed.params AS p, seed.picks AS k
) AS d
JOIN seed.countries AS c USING (country_code)
ORDER BY d.customer_id;

CREATE UNLOGGED TABLE seed.totals AS
SELECT MAX(customer_id) AS n_customers FROM customers;
