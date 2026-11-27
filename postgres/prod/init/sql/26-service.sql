-- customer_addresses, product_reviews and support_tickets.

-- Every customer has a default address, whose id is the customer's own.
INSERT INTO customer_addresses (address_id, customer_id, label, line1, city, postal_code, country_code, is_default, created_at, updated_at)
SELECT c.customer_id, c.customer_id, 'home',
       (1 + FLOOR(RANDOM() * 220))::INT || ' ' || (ARRAY['Oak Street', 'Maple Avenue', 'High Street', 'Station Road',
         'Church Lane', 'Park Road', 'Mill Lane', 'Victoria Road', 'King Street', 'Queen Street', 'Riverside Drive',
         'Elm Street', 'Cedar Court', 'Sunset Boulevard', 'Harbour View', 'Market Square', 'Garden Way', 'Hillcrest Road',
         'Lakeview Terrace', 'Willow Close'])[1 + FLOOR(RANDOM() * 20)::INT],
       k.cities[1 + FLOOR(RANDOM() * CARDINALITY(k.cities))::INT],
       LPAD(FLOOR(10000 + RANDOM() * 89999)::TEXT, 5, '0'),
       c.country_code, TRUE, c.created_at, c.created_at
FROM customers AS c
JOIN seed.countries AS k USING (country_code)
ORDER BY c.customer_id;

-- Three customers in ten added a second address later, in the same country.
-- 13-orders.sql computes the same ids when it ships an order there.
INSERT INTO customer_addresses (address_id, customer_id, label, line1, city, postal_code, country_code, is_default, created_at, updated_at)
SELECT t.n_customers + (c.customer_id / 10) * 3 + c.customer_id % 10 + 1, c.customer_id,
       CASE WHEN RANDOM() < 0.7 THEN 'work' ELSE 'other' END,
       (1 + FLOOR(RANDOM() * 220))::INT || ' ' || (ARRAY['Bridge Street', 'Canal Road', 'Forest Avenue', 'Orchard Lane',
         'Meadow Drive', 'College Road', 'Windmill Hill', 'Chapel Street', 'Spring Gardens', 'North Parade'])[1 + FLOOR(RANDOM() * 10)::INT],
       k.cities[1 + FLOOR(RANDOM() * CARDINALITY(k.cities))::INT],
       LPAD(FLOOR(10000 + RANDOM() * 89999)::TEXT, 5, '0'),
       c.country_code, FALSE, x.added_at, x.added_at
FROM customers AS c
JOIN seed.countries AS k USING (country_code)
CROSS JOIN seed.totals AS t
CROSS JOIN seed.params AS p
-- Before the customer's first order: an order may ship to this address.
CROSS JOIN LATERAL (SELECT c.created_at + INTERVAL '1 minute' * RANDOM() AS added_at) AS x
WHERE c.customer_id % 10 < 3
ORDER BY 1;

-- About one delivered line in twenty gets a review, within a few weeks.
-- Some products are simply better liked than others, and a late delivery costs stars.
INSERT INTO product_reviews (review_id, product_id, customer_id, order_item_id, rating, title, body, status, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY created_at, order_item_id), product_id, customer_id, order_item_id, rating,
       (ARRAY[ARRAY['Very disappointed', 'Would not buy again', 'Not what I ordered', 'Broke within days'],
              ARRAY['Below expectations', 'Not great', 'Had some problems', 'Expected better'],
              ARRAY['It is okay', 'Average', 'Does the job', 'Fine for the price'],
              ARRAY['Pretty good', 'Happy with it', 'Good value', 'Works well'],
              ARRAY['Excellent', 'Love it', 'Highly recommended', 'Exactly what I wanted']])[rating][1 + FLOOR(u_title * 4)::INT],
       (ARRAY['Arrived in poor condition and did not work as described.',
              'Quality is lower than the photos suggest. I had to contact support.',
              'Nothing special, but it does what it should.',
              'Good quality and it arrived on time. A small detail could be better.',
              'Great quality, fast delivery, and it looks even better in person.'])[rating],
       CASE WHEN u_status < 0.03 THEN 'hidden'
            WHEN u_status < 0.08 AND created_at > seeded_at - INTERVAL '2 days' THEN 'pending'
            ELSE 'published' END,
       created_at, created_at
FROM (
  SELECT r.*,
         CASE WHEN r.score < 0.07 THEN 1 WHEN r.score < 0.13 THEN 2 WHEN r.score < 0.23 THEN 3
              WHEN r.score < 0.48 THEN 4 ELSE 5 END AS rating
  FROM (
    SELECT i.product_id, o.customer_id, i.order_item_id, p.seeded_at,
           o.delivered_at + INTERVAL '1 day' * (1 + 24 * POWER(RANDOM(), 1.5)) AS created_at,
           RANDOM() + ((i.product_id * 2654435761) % 1000 / 1000.0 - 0.5) * 0.35
                    - CASE WHEN o.is_late THEN 0.18 ELSE 0 END AS score,
           RANDOM() AS u_title, RANDOM() AS u_status, RANDOM() AS u_sample
    FROM seed.items AS i
    JOIN seed.orders AS o USING (order_id)
    CROSS JOIN seed.params AS p
    WHERE o.delivered_at IS NOT NULL
  ) AS r
  WHERE r.u_sample < 0.055 AND r.created_at <= r.seeded_at
) AS reviews;

-- About 6% of orders lead to a support request, more when something went
-- wrong, and a few customers write in without an order.
INSERT INTO support_tickets (ticket_id, customer_id, order_id, category, priority, channel, status,
                             opened_at, first_response_at, resolved_at, satisfaction_score, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY opened_at, customer_id), customer_id, order_id, category, priority, channel,
       CASE WHEN resolved_raw <= seeded_at - INTERVAL '7 days' THEN 'closed'
            WHEN resolved_raw <= seeded_at THEN 'resolved'
            WHEN responded_raw <= seeded_at AND u_wait < 0.4 THEN 'pending'
            ELSE 'open' END,
       opened_at,
       CASE WHEN responded_raw <= seeded_at THEN responded_raw END,
       CASE WHEN resolved_raw <= seeded_at THEN resolved_raw END,
       -- Fewer than half answer the survey; a slow resolution costs points.
       CASE WHEN resolved_raw <= seeded_at AND u_survey < 0.45 THEN
         CASE WHEN u_score - slow_penalty < 0.08 THEN 1 WHEN u_score - slow_penalty < 0.16 THEN 2
              WHEN u_score - slow_penalty < 0.30 THEN 3 WHEN u_score - slow_penalty < 0.60 THEN 4 ELSE 5 END
       END,
       opened_at, LEAST(seeded_at, GREATEST(opened_at, responded_raw, resolved_raw))
FROM (
  SELECT t.*,
         t.opened_at + INTERVAL '1 hour' * t.response_hours AS responded_raw,
         t.opened_at + INTERVAL '1 hour' * (t.response_hours + 0.5 + 140 * POWER(t.u_resolve, 3)) AS resolved_raw,
         CASE WHEN t.response_hours + 0.5 + 140 * POWER(t.u_resolve, 3) > 48 THEN 0.2 ELSE 0 END AS slow_penalty
  FROM (
    SELECT s.*,
           -- Chat and phone are answered within minutes, email within a working day.
           CASE WHEN s.channel = 'email' THEN 0.5 + 20 * s.u_respond ELSE 0.02 + 0.5 * s.u_respond END
             * CASE s.priority WHEN 'high' THEN 0.5 WHEN 'low' THEN 1.5 ELSE 1 END AS response_hours
    FROM (
      SELECT d.customer_id, d.order_id, d.opened_at, d.seeded_at,
             d.u_respond, d.u_resolve, d.u_wait, d.u_survey, d.u_score,
             CASE WHEN d.problem IS NOT NULL AND d.u_category < 0.7 THEN d.problem
                  WHEN d.order_id IS NULL THEN CASE WHEN d.u_category < 0.75 THEN 'account' ELSE 'other' END
                  WHEN d.u_category < 0.30 THEN 'product' WHEN d.u_category < 0.60 THEN 'delivery'
                  WHEN d.u_category < 0.75 THEN 'payment' WHEN d.u_category < 0.85 THEN 'returns' ELSE 'other' END AS category,
             CASE WHEN d.u_priority < 0.12 THEN 'high' WHEN d.u_priority < 0.80 THEN 'normal' ELSE 'low' END AS priority,
             CASE WHEN d.u_channel < 0.50 THEN 'email' WHEN d.u_channel < 0.85 THEN 'chat' ELSE 'phone' END AS channel
      FROM (
        SELECT o.customer_id, o.order_id, p.seeded_at,
               COALESCE(r.requested_at, o.delivered_at, o.shipped_at, o.ordered_at) + INTERVAL '1 day' * (0.1 + 6 * RANDOM()) AS opened_at,
               CASE WHEN r.order_id IS NOT NULL THEN 'returns'
                    WHEN o.is_late OR o.is_lost THEN 'delivery'
                    WHEN o.status = 'cancelled' THEN 'payment' END AS problem,
               RANDOM() AS u_category, RANDOM() AS u_priority, RANDOM() AS u_channel, RANDOM() AS u_respond,
               RANDOM() AS u_resolve, RANDOM() AS u_wait, RANDOM() AS u_survey, RANDOM() AS u_score
        FROM seed.orders AS o
        LEFT JOIN seed.returns AS r USING (order_id)
        CROSS JOIN seed.params AS p
        -- A problem triples the chance of a ticket.
        WHERE o.u_ticket < CASE WHEN r.order_id IS NOT NULL OR o.is_late OR o.is_lost OR o.status = 'cancelled' THEN 0.15 ELSE 0.045 END
        UNION ALL
        SELECT c.customer_id, NULL, p.seeded_at,
               c.created_at + (p.seeded_at - c.created_at) * RANDOM(),
               NULL, RANDOM(), RANDOM(), RANDOM(), RANDOM(), RANDOM(), RANDOM(), RANDOM(), RANDOM()
        FROM customers AS c CROSS JOIN seed.params AS p
        WHERE c.customer_id % 110 = 0
      ) AS d
      WHERE d.opened_at <= d.seeded_at
    ) AS s
  ) AS t
) AS tickets;
