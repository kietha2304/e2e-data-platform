-- Advertising: campaigns, ads, keywords, clicks, daily results and the ad
-- credit ledger. Runs beside 20-lifecycle.sql; it needs only the order lines.

-- Sorting two and a half million clicks by time is this session's main work.
SET work_mem = '128MB';

-- ------------------------------------------------------- campaigns and ads
-- An advertising shop runs a search campaign, usually a discovery campaign and
-- sometimes one for the shop itself. active_from and active_to bound the time
-- its ads can be clicked: a campaign may have ended, or be paused, by now.
CREATE UNLOGGED TABLE seed.ad_campaigns AS
SELECT ROW_NUMBER() OVER (ORDER BY x.created_at, s.shop_id, t.campaign_type) AS ad_campaign_id, s.shop_id, s.market_code, s.n_products, s.first_product_id,
       t.campaign_type, x.created_at, x.created_at + INTERVAL '1 hour' * (1 + 30 * x.u_plan) AS starts_at,
       CASE WHEN x.u_end < 0.30 THEN x.stops_at END AS ends_at,
       CASE WHEN x.u_end < 0.30 THEN 'ended' WHEN x.u_end < 0.38 THEN 'paused' ELSE 'ongoing' END AS status,
       x.created_at + INTERVAL '1 hour' * (1 + 30 * x.u_plan) AS active_from,
       CASE WHEN x.u_end < 0.38 THEN x.stops_at ELSE 'infinity' END AS active_to,
       CASE WHEN x.u_bid < 0.45 THEN 'auto' ELSE 'manual' END AS bidding_strategy, x.u_budget,
       -- How well the shop's ads do, the same for all its campaigns: some shops waste their budget, some earn it
       -- back many times. (Three uniform numbers added up are close enough to a bell curve.)
       EXP((seed.h(s.shop_id, 43) + seed.h(s.shop_id, 44) + seed.h(s.shop_id, 45) - 1.5) * 0.9) AS skill, EXP(RANDOM_NORMAL(0, 0.35)) AS bid_level
FROM seed.shops AS s
CROSS JOIN seed.params AS p
CROSS JOIN (VALUES ('search', 1.00), ('discovery', 0.70), ('shop', 0.25)) AS t(campaign_type, share)
CROSS JOIN LATERAL (SELECT RANDOM() AS u_has, RANDOM() AS u_start, RANDOM() AS u_end, RANDOM() AS u_stop, RANDOM() AS u_plan, RANDOM() AS u_bid, RANDOM() AS u_budget WHERE s.shop_id > 0) AS u
CROSS JOIN LATERAL (
  SELECT GREATEST(p.year_start - INTERVAL '300 days', s.active_from + INTERVAL '72 hours') AS earliest
) AS e
-- Two campaigns in three of a long-standing shop started before the seeded year, so that advertising is
-- as common at its beginning as at its end.
CROSS JOIN LATERAL (SELECT e.earliest + (p.seeded_at - INTERVAL '20 days' - e.earliest) * POWER(u.u_start, 2) AS created_at) AS c
-- A campaign that stops runs for at least two weeks, and stops within the seeded year.
CROSS JOIN LATERAL (
  SELECT c.created_at, GREATEST(c.created_at, p.year_start) + INTERVAL '15 days' + (p.seeded_at - INTERVAL '16 days' - GREATEST(c.created_at, p.year_start)) * u.u_stop AS stops_at, u.*
) AS x
WHERE s.is_advertiser AND u.u_has < t.share AND s.active_from < p.seeded_at - INTERVAL '30 days';

-- A campaign advertises up to six of the shop's best sellers that are always
-- on sale; a shop campaign just the best one. conversion and click_through are
-- what the ad achieves; cost_weight is its cost per click before scaling.
CREATE UNLOGGED TABLE seed.ads AS
SELECT ROW_NUMBER() OVER (ORDER BY c.ad_campaign_id, pos) AS ad_id, c.ad_campaign_id, c.shop_id, c.market_code, c.campaign_type, c.first_product_id + pos AS product_id,
       c.active_from, c.active_to, c.status, c.created_at,
       LEAST(0.08, GREATEST(0.02, CASE c.campaign_type WHEN 'search' THEN 0.058 WHEN 'discovery' THEN 0.029 ELSE 0.026 END * c.skill * (0.8 + 0.4 * RANDOM()))) AS conversion,
       LEAST(0.04, GREATEST(0.01, CASE c.campaign_type WHEN 'search' THEN 0.026 WHEN 'discovery' THEN 0.017 ELSE 0.020 END * (0.6 + 0.8 * RANDOM()))) AS click_through,
       c.bid_level * CASE c.campaign_type WHEN 'search' THEN 1.25 WHEN 'discovery' THEN 0.8 ELSE 1 END * (0.8 + 0.4 * RANDOM()) AS cost_weight
FROM seed.ad_campaigns AS c
CROSS JOIN LATERAL GENERATE_SERIES(0, LEAST(c.n_products - 1, CASE WHEN c.campaign_type = 'shop' THEN 0 ELSE (c.ad_campaign_id % 7)::INT END)) AS pos
WHERE pos % 4 <> 3;
ANALYZE seed.ad_campaigns, seed.ads;

-- ------------------------------------------------------------- attribution
-- Order lines credited to an ad: the buyer clicked the ad for the product,
-- usually minutes and at most seven days before ordering. The click is made
-- up here, from the order. One line is credited to one ad.
CREATE UNLOGGED TABLE seed.ad_conversions AS
SELECT DISTINCT ON (c.order_item_id) c.*
FROM (
  SELECT i.order_item_id, i.order_id, i.user_id, i.market_code, i.quantity, i.unit_price * i.quantity AS line_amount, a.ad_id, a.campaign_type,
         GREATEST(a.active_from, u.created_at + INTERVAL '1 minute',
                  i.ordered_at - INTERVAL '1 second' * CASE WHEN x.u_gap < 0.60 THEN 60 + 3540 * x.u_when WHEN x.u_gap < 0.85 THEN 3600 + 82800 * x.u_when ELSE 86400 + 510000 * x.u_when END) AS clicked_at,
         i.ordered_at, x.u_pick
  FROM seed.items AS i
  JOIN seed.ads AS a ON a.product_id = i.product_id
  JOIN seed.users AS u ON u.user_id = i.user_id
  CROSS JOIN LATERAL (SELECT RANDOM() AS u_credit, RANDOM() AS u_gap, RANDOM() AS u_when, RANDOM() AS u_pick WHERE i.order_item_id > 0) AS x
  WHERE i.ordered_at > a.active_from AND i.ordered_at < a.active_to
    -- Search ads win the sale far more often than discovery ads.
    AND x.u_credit < CASE a.campaign_type WHEN 'search' THEN 0.315 WHEN 'discovery' THEN 0.15 ELSE 0.095 END
) AS c
WHERE c.clicked_at < c.ordered_at - INTERVAL '30 seconds'
ORDER BY c.order_item_id, c.u_pick;

-- How many clicks each ad gets besides those that led to an order: what its
-- conversion rate implies, and a trickle for an ad that sold nothing. The cost
-- per click is scaled per market so that all ad spend comes to 2.5% of sales.
CREATE UNLOGGED TABLE seed.ad_plans AS
WITH counted AS (
  SELECT a.*, COALESCE(c.n, 0) AS n_conversions,
         GREATEST(0, LEAST(365, FLOOR(EXTRACT(EPOCH FROM LEAST(p.seeded_at, a.active_to) - m.day0) / 86400)::INT - CASE WHEN a.active_to = 'infinity' THEN 0 ELSE 1 END)) AS day_hi,
         GREATEST(0, FLOOR(EXTRACT(EPOCH FROM a.active_from - m.day0) / 86400)::INT + 1) AS day_lo,
         m.unit, m.sales
  FROM seed.ads AS a
  CROSS JOIN seed.params AS p
  JOIN (
    SELECT k.market_code, k.unit, d.day0, i.sales
    FROM seed.markets AS k
    JOIN (SELECT market_code, MIN(day_start) AS day0 FROM seed.days GROUP BY market_code) AS d USING (market_code)
    JOIN (SELECT market_code, SUM(unit_price * quantity) AS sales FROM seed.items GROUP BY market_code) AS i USING (market_code)
  ) AS m USING (market_code)
  LEFT JOIN (SELECT ad_id, COUNT(*) AS n FROM seed.ad_conversions GROUP BY ad_id) AS c USING (ad_id)
), sized AS (
  SELECT c.*, CASE WHEN c.day_hi < c.day_lo THEN 0
                   ELSE ROUND(c.n_conversions * (1 / c.conversion - 1) + (c.day_hi - c.day_lo + 1) * 0.12 * RANDOM())::INT END AS n_other_clicks
  FROM counted AS c
)
SELECT s.*, lo.slot_lo, hi.slot_hi,
       (0.025 * s.sales / NULLIF(SUM((s.n_conversions + s.n_other_clicks) * s.cost_weight) OVER (PARTITION BY s.market_code), 0) * s.cost_weight)::NUMERIC AS cost_per_click,
       -- Money smaller than a hundredth of the market's round amount is not used for bids and clicks.
       CASE WHEN s.unit >= 100 THEN 0 ELSE 2 END AS decimals,
       1 + COALESCE(SUM(CASE WHEN s.campaign_type = 'search' THEN 3 ELSE 0 END) OVER (ORDER BY s.ad_id ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS first_keyword_id
FROM sized AS s
LEFT JOIN seed.days AS lo ON lo.market_code = s.market_code AND lo.day_no = s.day_lo
LEFT JOIN seed.days AS hi ON hi.market_code = s.market_code AND hi.day_no = s.day_hi;

-- A search ad bids on three terms. Two are terms buyers of the market really
-- search for, in the product's top-level category: the name of the product's
-- own category if that is one of them, else the most searched; and one other.
-- The third is the seller's own idea, a longer phrase that nobody searches.
CREATE UNLOGGED TABLE seed.ad_keywords AS
SELECT a.first_keyword_id + n - 1 AS ad_keyword_id, a.ad_id,
       (ARRAY[k.first_term, k.second_term, k.own_term || ' ' || (ARRAY['original', 'best price', 'free shipping', 'on sale', 'ready stock'])[1 + (a.ad_id % 5)::INT]])[n] AS keyword,
       CASE WHEN n = 3 THEN 'exact' ELSE 'broad' END AS match_type,
       GREATEST(0.01, ROUND(a.cost_per_click * (1.3 + 0.9 * RANDOM())::NUMERIC, a.decimals))::NUMERIC(14, 2) AS bid_amount,
       CASE WHEN RANDOM() < 0.06 THEN 'paused' ELSE 'active' END AS status, a.created_at
FROM seed.ad_plans AS a
JOIN seed.products AS p USING (product_id)
JOIN seed.categories AS c3 ON c3.category_id = p.category_id
JOIN seed.categories AS c2 ON c2.category_id = c3.parent_category_id
LEFT JOIN seed.category_terms AS t ON t.market_code = a.market_code AND t.l1_id = p.l1_id
CROSS JOIN LATERAL (
  SELECT LOWER(c3.name) AS own_term,
         CASE WHEN LOWER(c3.name) = ANY (t.head_terms) THEN LOWER(c3.name) WHEN LOWER(c2.name) = ANY (t.head_terms) THEN LOWER(c2.name)
              ELSE COALESCE(t.head_terms[1], LOWER(c3.name)) END AS first_term
) AS f
CROSS JOIN LATERAL (
  SELECT f.own_term, f.first_term,
         -- Another much-searched term of the category; where there is none, the name of the product's own category or of its parent.
         COALESCE((ARRAY_REMOVE(t.head_terms, f.first_term))[1 + (a.ad_id % GREATEST(1, CARDINALITY(t.head_terms) - 1))::INT],
                  CASE WHEN f.first_term = LOWER(c3.name) THEN LOWER(c2.name) ELSE LOWER(c3.name) END) AS second_term
) AS k
CROSS JOIN GENERATE_SERIES(1, 3) AS n
WHERE a.campaign_type = 'search';
ANALYZE seed.ad_plans, seed.ad_keywords;

-- ------------------------------------------------------------------ clicks
CREATE UNLOGGED TABLE seed.ad_clicks AS
SELECT ROW_NUMBER() OVER (ORDER BY c.clicked_at, c.ad_id, c.user_id) AS ad_click_id, c.ad_id, c.shop_id, c.market_code, c.user_id, c.order_item_id, c.clicked_at, c.local_date,
       k.ad_keyword_id,
       CASE c.campaign_type WHEN 'search' THEN 'search' WHEN 'shop' THEN 'shop_page'
                            ELSE CASE WHEN c.u_placement < 0.6 THEN 'daily_discover' ELSE 'similar_products' END END AS placement,
       -- A click costs around the ad's usual price, and never more than the keyword's bid.
       LEAST(COALESCE(k.bid_amount, 'infinity'), GREATEST(0.01, ROUND(c.cost_per_click * (0.6 + 0.8 * c.u_cost)::NUMERIC, c.decimals)))::NUMERIC(14, 2) AS cost
FROM (
  -- Clicks that led to nothing: any user of the market, on a day drawn by its weight from the ad's running time.
  SELECT a.ad_id, a.shop_id, a.market_code, a.campaign_type, a.cost_per_click, a.decimals, a.first_keyword_id, NULL::BIGINT AS order_item_id,
         100 * FLOOR(x.u_user * d.n_users_before / 100)::BIGINT + m.slots[1 + FLOOR(x.u_slot * m.share)::INT] AS user_id,
         d.day_start + INTERVAL '1 second' * (86400 * d.day_fraction * seed.time_of_day(x.u_time)) AS clicked_at, d.local_date,
         x.u_cost, x.u_keyword, x.u_placement
  FROM seed.ad_plans AS a
  JOIN seed.markets AS m USING (market_code)
  CROSS JOIN LATERAL GENERATE_SERIES(1, a.n_other_clicks) AS g
  CROSS JOIN LATERAL (SELECT RANDOM() AS u_day, RANDOM() AS u_user, RANDOM() AS u_slot, RANDOM() AS u_time, RANDOM() AS u_cost, RANDOM() AS u_keyword, RANDOM() AS u_placement WHERE g > 0) AS x
  JOIN seed.day_slots AS ds ON ds.market_code = a.market_code AND ds.slot = a.slot_lo + FLOOR(x.u_day * (a.slot_hi - a.slot_lo))::INT
  JOIN seed.days AS d ON d.market_code = a.market_code AND d.day_no = ds.day_no
  UNION ALL
  SELECT a.ad_id, a.shop_id, a.market_code, a.campaign_type, a.cost_per_click, a.decimals, a.first_keyword_id, c.order_item_id,
         c.user_id, c.clicked_at, (c.clicked_at AT TIME ZONE m.timezone)::DATE, RANDOM(), RANDOM(), RANDOM()
  FROM seed.ad_conversions AS c JOIN seed.ad_plans AS a USING (ad_id) JOIN seed.markets AS m ON m.market_code = a.market_code
) AS c
LEFT JOIN seed.ad_keywords AS k ON c.campaign_type = 'search' AND k.ad_keyword_id = c.first_keyword_id + FLOOR(c.u_keyword * 3)::INT;
ANALYZE seed.ad_clicks;

-- For 40-orders.sql: the click each credited line points to.
CREATE UNLOGGED TABLE seed.item_ads AS
SELECT c.order_item_id, v.order_id, c.ad_click_id FROM seed.ad_clicks AS c JOIN seed.ad_conversions AS v USING (order_item_id);
-- For 35-traffic.sql: clicks per product and day.
CREATE UNLOGGED TABLE seed.ad_click_days AS
SELECT a.product_id, c.local_date, COUNT(*) AS clicks FROM seed.ad_clicks AS c JOIN seed.ads AS a USING (ad_id) GROUP BY 1, 2;
ANALYZE seed.item_ads, seed.ad_click_days;

-- ---------------------------------------------------------- the ad tables
INSERT INTO ad_campaigns (ad_campaign_id, shop_id, name, campaign_type, bidding_strategy, daily_budget, status, starts_at, ends_at, created_at, updated_at)
SELECT c.ad_campaign_id, c.shop_id,
       INITCAP(c.campaign_type) || ' ads ' || TO_CHAR(c.created_at, 'Mon YYYY'), c.campaign_type, c.bidding_strategy,
       -- Seven in ten cap the day's spend, at a few dozen clicks' worth.
       CASE WHEN c.u_budget < 0.7 THEN seed.round_to(a.cost_per_click::FLOAT8 * (30 + 300 * c.u_budget), m.unit * 10) END,
       c.status, c.starts_at, c.ends_at, c.created_at, COALESCE(NULLIF(c.active_to, 'infinity'), c.created_at)
FROM seed.ad_campaigns AS c JOIN seed.markets AS m USING (market_code)
LEFT JOIN (SELECT ad_campaign_id, MAX(cost_per_click) AS cost_per_click FROM seed.ad_plans GROUP BY ad_campaign_id) AS a USING (ad_campaign_id)
ORDER BY c.ad_campaign_id;

INSERT INTO ads (ad_id, ad_campaign_id, product_id, status, created_at, updated_at)
SELECT ad_id, ad_campaign_id, product_id, CASE status WHEN 'ongoing' THEN 'active' ELSE status END, created_at, COALESCE(NULLIF(active_to, 'infinity'), created_at)
FROM seed.ads ORDER BY ad_id;

INSERT INTO ad_keywords (ad_keyword_id, ad_id, keyword, match_type, bid_amount, status, created_at, updated_at)
SELECT ad_keyword_id, ad_id, keyword, match_type, bid_amount, status, created_at, created_at FROM seed.ad_keywords ORDER BY ad_keyword_id;

INSERT INTO ad_clicks (ad_click_id, ad_id, ad_keyword_id, user_id, placement, cost, clicked_at)
SELECT ad_click_id, ad_id, ad_keyword_id, user_id, placement, cost, clicked_at FROM seed.ad_clicks ORDER BY ad_click_id;

-- Results per ad, day and placement. Orders and sales count on the day of the
-- click that earned them. Impressions follow from the ad's click-through rate.
INSERT INTO ad_daily_stats (ad_id, stat_date, placement, impressions, clicks, spend, orders, items_sold, sales_amount, updated_at)
SELECT c.ad_id, c.local_date, c.placement,
       CEIL(c.clicks / LEAST(0.04, GREATEST(0.01, a.click_through * (0.7 + 0.6 * seed.h(c.ad_id, (c.local_date - DATE '2020-01-01'))))))::INT,
       c.clicks, c.spend, COALESCE(v.orders, 0), COALESCE(v.items_sold, 0), COALESCE(v.sales_amount, 0),
       LEAST(p.seeded_at, (c.local_date + 1)::TIMESTAMP AT TIME ZONE m.timezone)
FROM (SELECT ad_id, market_code, local_date, placement, COUNT(*) AS clicks, SUM(cost) AS spend FROM seed.ad_clicks GROUP BY ad_id, market_code, local_date, placement) AS c
JOIN seed.ads AS a USING (ad_id)
JOIN seed.markets AS m ON m.market_code = c.market_code
CROSS JOIN seed.params AS p
LEFT JOIN (
  SELECT c.ad_id, c.local_date, c.placement, COUNT(DISTINCT v.order_id) AS orders, SUM(v.quantity) AS items_sold, SUM(v.line_amount) AS sales_amount
  FROM seed.ad_clicks AS c JOIN seed.ad_conversions AS v USING (order_item_id)
  GROUP BY c.ad_id, c.local_date, c.placement
) AS v USING (ad_id, local_date, placement)
ORDER BY c.ad_id, c.local_date, c.placement;

-- ----------------------------------------------------------- ad credit
-- A shop's spend is taken from its credit once a day. Six shops in ten got
-- free credit when they first advertised; after that the shop buys credit in
-- equal lots, each one on the day the spend would otherwise exceed what it has
-- bought, so the balance never goes below zero.
CREATE UNLOGGED TABLE seed.ad_credit AS
WITH daily AS (
  SELECT c.shop_id, c.market_code, c.local_date, SUM(c.cost) AS spend FROM seed.ad_clicks AS c GROUP BY 1, 2, 3
), shops AS (
  SELECT d.shop_id, d.market_code, m.unit, m.timezone,
         CASE WHEN seed.h(d.shop_id, 41) < 0.6 THEN seed.round_to(5 / m.usd_rate, m.unit * 10) ELSE 0 END AS free_credit,
         -- A lot is about two weeks of the shop's spend, in a round amount.
         seed.round_to(GREATEST(5 / m.usd_rate, SUM(d.spend)::FLOAT8 / COUNT(*) * 14), m.unit * 100) AS lot,
         (SELECT MIN(c.created_at) FROM seed.ad_campaigns AS c WHERE c.shop_id = d.shop_id) AS first_campaign_at
  FROM daily AS d JOIN seed.markets AS m USING (market_code)
  GROUP BY d.shop_id, d.market_code, m.unit, m.timezone, m.usd_rate
), running AS (
  SELECT d.*, s.lot, s.free_credit, s.timezone,
         CEIL(GREATEST(0, SUM(d.spend) OVER (PARTITION BY d.shop_id ORDER BY d.local_date) - s.free_credit) / s.lot)::INT AS lots_so_far
  FROM daily AS d JOIN shops AS s USING (shop_id)
), stepped AS (
  SELECT r.*, r.lots_so_far - COALESCE(LAG(r.lots_so_far) OVER (PARTITION BY r.shop_id ORDER BY r.local_date), 0) AS new_lots,
         r.local_date::TIMESTAMP AT TIME ZONE r.timezone AS day_start,
         LEAST(p.seeded_at, (r.local_date + 1)::TIMESTAMP AT TIME ZONE r.timezone) AS day_end
  FROM running AS r CROSS JOIN seed.params AS p
)
SELECT shop_id, 'free_credit' AS transaction_type, free_credit AS amount, first_campaign_at AS created_at FROM shops WHERE free_credit > 0
UNION ALL
SELECT shop_id, 'daily_spend', -spend, day_end FROM stepped
UNION ALL
SELECT s.shop_id, 'top_up', s.lot, s.day_start + (s.day_end - s.day_start) * 0.9 * (g - RANDOM()) / s.new_lots
FROM stepped AS s CROSS JOIN LATERAL GENERATE_SERIES(1, s.new_lots) AS g;

INSERT INTO ad_credit_transactions (ad_credit_transaction_id, shop_id, transaction_type, amount, created_at)
SELECT ROW_NUMBER() OVER (ORDER BY created_at, shop_id, transaction_type DESC), shop_id, transaction_type, amount, created_at FROM seed.ad_credit;

-- For 44-settlement.sql, which lets some lots be paid from the seller's wallet.
CREATE UNLOGGED TABLE seed.ad_topups AS
SELECT ROW_NUMBER() OVER (ORDER BY created_at, shop_id) AS topup_no, shop_id, amount, created_at FROM seed.ad_credit WHERE transaction_type = 'top_up';
ANALYZE seed.ad_credit, seed.ad_topups;
