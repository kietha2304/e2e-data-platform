-- The calendar of the seeded year, per market, and the platform's campaigns.

-- Holidays that move from year to year, when shops close or buyers stock up.
-- A date outside the seeded year is simply not used.
CREATE UNLOGGED TABLE seed.holidays (market_code TEXT, first_day DATE, last_day DATE, factor FLOAT8, name TEXT);
INSERT INTO seed.holidays VALUES
  ('VN', '2026-02-14', '2026-02-22', 0.45, 'Tet'), ('VN', '2027-02-03', '2027-02-11', 0.45, 'Tet'),
  ('SG', '2026-02-16', '2026-02-19', 0.70, 'Chinese New Year'), ('MY', '2026-02-16', '2026-02-19', 0.75, 'Chinese New Year'),
  ('SG', '2027-02-05', '2027-02-08', 0.70, 'Chinese New Year'), ('MY', '2027-02-05', '2027-02-08', 0.75, 'Chinese New Year'),
  ('ID', '2026-02-19', '2026-03-15', 1.12, 'Ramadan'), ('MY', '2026-02-19', '2026-03-15', 1.08, 'Ramadan'),
  ('ID', '2026-03-18', '2026-03-25', 0.60, 'Lebaran'), ('MY', '2026-03-19', '2026-03-23', 0.75, 'Hari Raya'),
  ('ID', '2027-02-08', '2027-03-06', 1.12, 'Ramadan'), ('ID', '2027-03-08', '2027-03-15', 0.60, 'Lebaran'),
  ('PH', '2026-04-02', '2026-04-04', 0.75, 'Holy Week'), ('PH', '2027-03-25', '2027-03-27', 0.75, 'Holy Week');

-- One row per market and local day: the 365 days before today, today so far
-- (day_no 365), and the 30 days after it, which only future campaigns use.
CREATE UNLOGGED TABLE seed.calendar AS
WITH days AS (
  SELECT m.market_code, m.timezone, g AS day_no, d.local_date, d.local_date::TIMESTAMP AT TIME ZONE m.timezone AS day_start,
         EXTRACT(MONTH FROM d.local_date)::INT AS mm, EXTRACT(DAY FROM d.local_date)::INT AS dd,
         EXTRACT(DOW FROM d.local_date)::INT AS dow,
         (DATE_TRUNC('month', d.local_date) + INTERVAL '1 month' - INTERVAL '1 day')::DATE - d.local_date AS days_to_month_end
  FROM seed.markets AS m CROSS JOIN seed.params AS p CROSS JOIN GENERATE_SERIES(0, 395) AS g
  CROSS JOIN LATERAL (SELECT (p.seeded_at AT TIME ZONE m.timezone)::DATE - 365 + g AS local_date) AS d
), typed AS (
  SELECT d.*,
         -- The event the day belongs to, if any. A double day beats a payday
         -- sale, which beats a brand day, which beats the Wednesday flash sale.
         -- The payday sale is on the 15th and on the last three days of the month.
         CASE WHEN mm = dd THEN 'double_day'
              WHEN dd = 15 OR days_to_month_end <= 2 THEN 'payday'
              WHEN dd = 18 + (mm * 3 + ASCII(market_code)) % 5 THEN 'brand_day'
              WHEN dow = 3 AND dd BETWEEN 2 AND 24 AND dd NOT BETWEEN mm - 1 AND mm + 1 AND (dd / 7 + mm + ASCII(market_code)) % 2 = 0 THEN 'flash_sale' END AS campaign_type,
         COALESCE((SELECT h.factor FROM seed.holidays AS h WHERE h.market_code = d.market_code AND d.local_date BETWEEN h.first_day AND h.last_day LIMIT 1), 1)
           * CASE WHEN market_code = 'TH' AND mm = 4 AND dd BETWEEN 12 AND 16 THEN 0.7
                  WHEN market_code = 'PH' AND mm = 12 AND dd IN (24, 25) THEN 0.7
                  WHEN (mm = 12 AND dd = 31) OR (mm = 1 AND dd = 1 AND market_code <> 'SG') THEN 0.85 ELSE 1 END AS holiday_factor
  FROM days AS d
)
SELECT t.market_code, t.timezone, t.day_no, t.local_date, t.day_start, t.mm, t.dd, t.campaign_type, t.days_to_month_end,
       -- Days of one event share a key: its first day.
       CASE WHEN t.campaign_type = 'payday' AND t.dd <> 15 THEN t.local_date - (2 - t.days_to_month_end) ELSE t.local_date END AS campaign_key,
       -- Steady growth of 60% over the year, a mild weekly pattern, and the events.
       (1 + 0.6 * t.day_no / 365.0)
         * (ARRAY[1.06, 1.02, 0.98, 0.97, 0.98, 0.97, 1.02])[1 + t.dow]
         * t.holiday_factor
         * CASE WHEN t.campaign_type = 'double_day' THEN (ARRAY[2.2, 2.6, 3.0, 2.8, 3.0, 3.4, 3.2, 3.4, 5.0, 3.8, 6.5, 5.5])[t.mm]
                -- Buyers hold back the day before a double day, and the sale spills into the day after.
                WHEN t.dd = t.mm - 1 THEN 0.9 WHEN t.dd = t.mm + 1 THEN 1.2
                -- Paydays: the 15th, the 25th, and most of all the last three days of the month.
                WHEN t.dd = 15 THEN 1.45 WHEN t.days_to_month_end <= 2 THEN (ARRAY[1.45, 1.38, 1.30])[1 + t.days_to_month_end]
                WHEN t.dd = 25 THEN 1.25
                WHEN t.campaign_type = 'brand_day' THEN 1.15 WHEN t.campaign_type = 'flash_sale' THEN 1.1 ELSE 1 END AS weight
FROM typed AS t;

CREATE UNLOGGED TABLE seed.campaigns AS
SELECT ROW_NUMBER() OVER (ORDER BY campaign_key, market_code) AS campaign_id, market_code, campaign_type, campaign_key,
       CASE campaign_type
         WHEN 'double_day' THEN MIN(mm) || '.' || MIN(dd) || ' ' || (ARRAY['New Year Sale', 'Fashion Sale', 'Mega Shopping Sale', 'Home Sale', 'Brands Festival',
           'Mid-Year Sale', 'Summer Sale', 'National Sale', 'Super Shopping Day', 'Brands Festival', 'Big Sale', 'Birthday Sale'])[MIN(mm)]
         WHEN 'payday' THEN CASE WHEN MIN(dd) = 15 THEN 'Mid-Month Sale ' ELSE 'Payday Sale ' END || TO_CHAR(MIN(local_date), 'Mon YYYY')
         WHEN 'brand_day' THEN 'Super Brand Day ' || TO_CHAR(MIN(local_date), 'Mon YYYY')
         ELSE 'Wednesday Flash Sale ' || TO_CHAR(MIN(local_date), 'DD Mon') END AS name,
       campaign_key::TIMESTAMP AT TIME ZONE timezone AS starts_at,
       (campaign_key + CASE WHEN campaign_type = 'payday' AND MIN(dd) <> 15 THEN 3 ELSE 1 END)::TIMESTAMP AT TIME ZONE timezone AS ends_at,
       -- Share of the products sold on the day that are enrolled in the event.
       CASE campaign_type WHEN 'double_day' THEN CASE WHEN MIN(mm) >= 9 THEN 0.85 ELSE 0.75 END
                          WHEN 'payday' THEN 0.62 WHEN 'brand_day' THEN 0.58 ELSE 0.55 END AS enrolled_share
FROM seed.calendar
WHERE campaign_type IS NOT NULL
GROUP BY market_code, timezone, campaign_type, campaign_key;

INSERT INTO platform_campaigns (campaign_id, market_code, name, campaign_type, starts_at, ends_at, created_at)
SELECT campaign_id, market_code, name, campaign_type, starts_at, ends_at, starts_at - INTERVAL '21 days'
FROM seed.campaigns ORDER BY campaign_id;

-- The days orders are placed on, with how many checkouts each gets and which
-- users exist. Users sign up along the curve orders follow in the largest
-- market; 35% of them were there before the year began.
CREATE UNLOGGED TABLE seed.days AS
WITH d AS (
  SELECT c.*, m.share, k.campaign_id, k.enrolled_share,
         CASE WHEN c.day_no = 365 THEN EXTRACT(EPOCH FROM p.seeded_at - c.day_start) / 86400.0 ELSE 1 END AS day_fraction,
         p.n_checkouts AS total_checkouts, p.n_users AS total_users
  FROM seed.calendar AS c
  JOIN seed.markets AS m USING (market_code)
  CROSS JOIN seed.params AS p
  LEFT JOIN seed.campaigns AS k USING (market_code, campaign_type, campaign_key)
  WHERE c.day_no <= 365
), w AS (
  SELECT d.*, d.weight * d.day_fraction AS w,
         SUM(d.weight * d.day_fraction) OVER (PARTITION BY d.market_code) AS w_total,
         SUM(d.weight * d.day_fraction) OVER (PARTITION BY d.market_code ORDER BY d.day_no) AS w_so_far
  FROM d
), signed_up AS (
  SELECT day_no, 0.35 + 0.65 * w_so_far / w_total AS share_so_far,
         0.35 + 0.65 * COALESCE(LAG(w_so_far, 2) OVER (ORDER BY day_no), 0) / w_total AS share_before
  FROM w WHERE market_code = 'ID'
)
SELECT w.market_code, w.day_no, w.local_date, w.day_start, w.day_fraction, w.mm, w.dd,
       w.campaign_type, w.campaign_id, COALESCE(w.enrolled_share, 0) AS enrolled_share,
       COALESCE(w.campaign_type = 'double_day', FALSE) AS is_double_day,
       EXTRACT(YEAR FROM w.local_date)::INT * 12 + w.mm AS month_no,
       ROUND(w.total_checkouts * w.share / 100.0 * w.w / w.w_total)::INT AS n_checkouts,
       -- Users that exist by the end of the day, in whole hundreds: who can place an order on it.
       (FLOOR(w.total_users * s.share_so_far / 100) * 100)::INT AS n_users_so_far,
       -- Users that had signed up two days before: who can do anything else on it.
       (FLOOR(w.total_users * s.share_before / 100) * 100)::INT AS n_users_before,
       -- The day's share of 10,000 slots, for drawing a day by its weight (see seed.day_slots).
       COALESCE(LAG(ROUND(10000 * w.w_so_far / w.w_total)::INT) OVER (PARTITION BY w.market_code ORDER BY w.day_no), 0) AS slot_lo,
       ROUND(10000 * w.w_so_far / w.w_total)::INT AS slot_hi
FROM w JOIN signed_up AS s USING (day_no);

-- Slot floor(random() * 10000) draws a day of the market by its weight; a
-- range of slots draws a day within a period.
CREATE UNLOGGED TABLE seed.day_slots AS
SELECT d.market_code, s AS slot, d.day_no FROM seed.days AS d CROSS JOIN LATERAL GENERATE_SERIES(d.slot_lo, d.slot_hi - 1) AS s;

ANALYZE seed.calendar, seed.campaigns, seed.days, seed.day_slots;
