-- product_daily_traffic and search_keyword_daily: the daily counts the
-- tracking service would publish.

-- A product has a row for a day on which it was ordered, on which one of its
-- ads was clicked, or on which it was merely looked at. Visitors are counted
-- back from the orders, at a conversion rate between 1% and 6%; every unit
-- ordered was put in a cart first, and more carts were filled than bought.
-- Adding up more than two million product days: by sorting, which also leaves
-- them in the order of the primary key for the insert.
SET work_mem = '128MB';
SET enable_hashagg = off;

INSERT INTO product_daily_traffic (product_id, traffic_date, impressions, page_views, unique_visitors, add_to_carts, likes, updated_at)
SELECT f.product_id, f.traffic_date, f.page_views * (6 + FLOOR(30 * seed.h(f.product_id, f.day_key + 4))::INT) + 1, f.page_views, f.visitors, f.add_to_carts,
       FLOOR(f.visitors * 0.05 * seed.h(f.product_id, f.day_key + 5))::INT, LEAST(p.seeded_at, (f.traffic_date + 1)::TIMESTAMP AT TIME ZONE f.timezone)
FROM (
  SELECT v.*, CEIL(v.visitors * (1.05 + 0.9 * seed.h(v.product_id, v.day_key + 3)))::INT AS page_views
  FROM (
    SELECT t.product_id, t.traffic_date, t.timezone, t.day_key, a.add_to_carts,
           GREATEST(a.add_to_carts + 2, CEIL(t.lines / (0.012 + 0.05 * seed.h(t.product_id, t.day_key))) + t.clicks + t.browsers)::INT AS visitors
    FROM (
      SELECT s.product_id, s.traffic_date, m.timezone, (s.traffic_date - DATE '2020-01-01') * 10 AS day_key,
             SUM(s.lines) AS lines, SUM(s.units) AS units, SUM(s.clicks) AS clicks, SUM(s.browsers) AS browsers
      FROM (
        SELECT i.product_id, i.market_code, i.local_date AS traffic_date, 1 AS lines, i.quantity AS units, 0 AS clicks, 0 AS browsers
        FROM seed.items AS i
        UNION ALL
        SELECT c.product_id, p.market_code, c.local_date, 0, 0, c.clicks, 0 FROM seed.ad_click_days AS c JOIN seed.products AS p USING (product_id)
        UNION ALL
        -- Days with visitors and no order: a few for most listed products, more for the well-placed ones.
        SELECT p.product_id, p.market_code, (x.seen_at AT TIME ZONE m.timezone)::DATE, 0, 0, 0, 1 + FLOOR(40 * POWER(RANDOM(), 3))::INT
        FROM seed.products AS p JOIN seed.markets AS m USING (market_code) CROSS JOIN seed.params AS k
        CROSS JOIN LATERAL GENERATE_SERIES(1, FLOOR(1.5 * POWER(seed.h(p.product_id, 6), 2) * CASE WHEN p.pos < 8 THEN 2 ELSE 1 END)::INT) AS g
        CROSS JOIN LATERAL (
          SELECT GREATEST(p.listed_at, k.year_start) + (LEAST(k.seeded_at, p.valid_to) - GREATEST(p.listed_at, k.year_start)) * RANDOM() AS seen_at WHERE g > 0
        ) AS x
        WHERE p.listed_at IS NOT NULL
      ) AS s
      JOIN seed.markets AS m USING (market_code)
      GROUP BY s.product_id, s.traffic_date, m.timezone
    ) AS t
    CROSS JOIN LATERAL (SELECT (t.units + FLOOR((t.lines * 25 + t.clicks + t.browsers) * (0.03 + 0.09 * seed.h(t.product_id, t.day_key + 1))))::INT AS add_to_carts) AS a
  ) AS v
) AS f
CROSS JOIN seed.params AS p
-- In the order of the primary key, so that its index is appended to.
ORDER BY f.product_id, f.traffic_date;

RESET enable_hashagg;

-- The sixty most searched terms per market and day, from the vocabulary of
-- 11-categories.sql. How often a term is searched follows its place in the
-- market and the day's shopping, give or take a quarter.
INSERT INTO search_keyword_daily (market_code, search_date, keyword, searches, result_clicks, updated_at)
SELECT r.market_code, r.local_date, r.keyword, GREATEST(1, ROUND(r.searches))::INT, (GREATEST(1, ROUND(r.searches)) * (0.35 + 0.4 * seed.h(r.term_no, r.day_no + 1)))::INT,
       LEAST(p.seeded_at, r.day_start + INTERVAL '24 hours')
FROM (
  SELECT d.market_code, d.local_date, d.day_start, d.day_no, t.keyword, t.term_no, x.searches,
         ROW_NUMBER() OVER (PARTITION BY d.market_code, d.day_no ORDER BY x.searches DESC, t.term_no) AS position
  FROM seed.days AS d
  JOIN seed.market_terms AS t USING (market_code)
  -- Buyers search a couple of hundred times for every checkout.
  CROSS JOIN LATERAL (SELECT d.n_checkouts * 200 * t.share_of_searches * (0.75 + 0.5 * seed.h(t.term_no * 400 + d.day_no, ASCII(d.market_code))) AS searches) AS x
) AS r
CROSS JOIN seed.params AS p
WHERE r.position <= 60
ORDER BY r.market_code, r.local_date, r.keyword;
