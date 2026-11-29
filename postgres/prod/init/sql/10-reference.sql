-- Reference data: markets, exchange rates, carriers, payment methods and
-- fulfilment centres. None of it scales with SEED_SCALE.
--
-- Also creates the "seed" schema. It holds the working tables the seed's
-- sessions share, and is dropped again in 99-finish.sql.

CREATE SCHEMA seed;

-- Sizes. Everything scales with SEED_SCALE: 1 is the marketplace with about a
-- million checkouts a year. checks.sql repeats the minimums.
CREATE UNLOGGED TABLE seed.params AS
SELECT
  s AS scale,
  GREATEST(5000, ROUND(1000000 * s))::INT AS n_checkouts,
  GREATEST(5000, ROUND(400000 * s))::INT / 100 * 100 AS n_users,
  GREATEST(120, ROUND(6000 * s))::INT AS n_shops,
  GREATEST(3000, ROUND(180000 * s))::INT AS n_products,
  DATE_TRUNC('second', NOW()) AS seeded_at,
  -- The seeded year starts 365 days before the earliest local midnight.
  DATE_TRUNC('day', NOW() AT TIME ZONE 'Asia/Manila') AT TIME ZONE 'Asia/Manila' - INTERVAL '365 days' AS year_start
FROM (SELECT :scale::NUMERIC AS s) AS p;

-- Pseudo-random numbers that depend only on an id, for decisions that several
-- sessions have to agree on without sharing a table. Both are inlined.
CREATE FUNCTION seed.h(BIGINT) RETURNS FLOAT8 LANGUAGE sql IMMUTABLE AS
$$ SELECT (HASHINT8($1)::BIGINT + 2147483648) / 4294967296.0 $$;
CREATE FUNCTION seed.h(BIGINT, INT) RETURNS FLOAT8 LANGUAGE sql IMMUTABLE AS
$$ SELECT (HASHINT8($1 * 1000003 + $2)::BIGINT + 2147483648) / 4294967296.0 $$;

-- A price as it would be written in the market: to the nearest 500 rupiah or
-- 1,000 dong (coarser for large amounts), whole baht and pesos, and ringgit
-- and Singapore dollars ending in .90 or .00.
CREATE FUNCTION seed.price_point(FLOAT8, TEXT) RETURNS NUMERIC LANGUAGE sql IMMUTABLE AS $$
SELECT (CASE $2
  WHEN 'IDR' THEN CASE WHEN $1 < 100000 THEN GREATEST(500, ROUND($1 / 500) * 500)
                       WHEN $1 < 1000000 THEN ROUND($1 / 1000) * 1000 ELSE ROUND($1 / 5000) * 5000 END
  WHEN 'VND' THEN CASE WHEN $1 < 1000000 THEN GREATEST(1000, ROUND($1 / 1000) * 1000) ELSE ROUND($1 / 10000) * 10000 END
  WHEN 'THB' THEN GREATEST(5, ROUND($1))
  WHEN 'PHP' THEN GREATEST(5, ROUND($1))
  ELSE CASE WHEN $1 < 60 THEN FLOOR($1) + 0.9 ELSE ROUND($1) END
END)::NUMERIC(14, 2) $$;

-- A fee, voucher value or click cost: a round amount in the market's money.
CREATE FUNCTION seed.round_to(FLOAT8, NUMERIC) RETURNS NUMERIC LANGUAGE sql IMMUTABLE AS
$$ SELECT (GREATEST(1, ROUND($1::NUMERIC / $2)) * $2)::NUMERIC(14, 2) $$;

-- Where in the day something happens, as a fraction of the day, from a uniform
-- number: little at night, a fifth in the morning, most in the evening with
-- the peak between 20:00 and 22:00.
CREATE FUNCTION seed.time_of_day(FLOAT8) RETURNS FLOAT8 LANGUAGE sql IMMUTABLE AS $$
SELECT CASE WHEN $1 < 0.05 THEN $1 / 0.05 * 0.29
            WHEN $1 < 0.25 THEN 0.29 + ($1 - 0.05) / 0.20 * 0.21
            WHEN $1 < 0.55 THEN 0.50 + ($1 - 0.25) / 0.30 * 0.25
            WHEN $1 < 0.75 THEN 0.75 + ($1 - 0.55) / 0.20 * 0.083
            WHEN $1 < 0.94 THEN 0.833 + ($1 - 0.75) / 0.19 * 0.084
            ELSE 0.917 + ($1 - 0.94) / 0.06 * 0.083 END $$;
-- On a double day the sale opens at midnight, and a sixth of the day's orders
-- arrive in its first two hours.
CREATE FUNCTION seed.time_of_sale_day(FLOAT8) RETURNS FLOAT8 LANGUAGE sql IMMUTABLE AS $$
SELECT CASE WHEN $1 < 0.16 THEN $1 / 0.16 * 0.083
            WHEN $1 < 0.20 THEN 0.083 + ($1 - 0.16) / 0.04 * 0.21
            WHEN $1 < 0.36 THEN 0.29 + ($1 - 0.20) / 0.16 * 0.21
            WHEN $1 < 0.60 THEN 0.50 + ($1 - 0.36) / 0.24 * 0.25
            WHEN $1 < 0.93 THEN 0.75 + ($1 - 0.60) / 0.33 * 0.167
            ELSE 0.917 + ($1 - 0.93) / 0.07 * 0.083 END $$;

-- The city of an address, from its id alone, so that the session that writes
-- addresses and the one that writes parcel scans agree. Large cities come first
-- in a market's list and are drawn more often.
CREATE FUNCTION seed.city_of(BIGINT, TEXT[]) RETURNS TEXT LANGUAGE sql IMMUTABLE AS
$$ SELECT $2[1 + FLOOR(POWER(seed.h($1, 3), 2) * CARDINALITY($2))::INT] $$;

-- ---------------------------------------------------------------- markets
-- share: percent of users and orders. usd_rate: US dollars per unit of money.
-- price_level: how prices compare with the regional average. cod_share: share
-- of orders paid in cash on delivery. confirm_days: days after delivery before
-- an order completes by itself. basket: how readily buyers add a second item.
-- ship_usd: a standard parcel's delivery charge. unit: the smallest round amount.
CREATE UNLOGGED TABLE seed.markets (
  market_code TEXT, name TEXT, currency_code TEXT, timezone TEXT, vat_rate NUMERIC, launched_on DATE,
  share INT, usd_rate FLOAT8, price_level FLOAT8, cod_share FLOAT8, cod_refusal FLOAT8, confirm_days INT,
  basket FLOAT8, ios_share FLOAT8, ship_usd FLOAT8, unit NUMERIC, dial TEXT, postal_digits INT,
  cities TEXT[], districts TEXT[], streets TEXT[]
);
INSERT INTO seed.markets VALUES
  ('ID', 'Indonesia', 'IDR', 'Asia/Jakarta', 0.11, '2015-12-01', 34, 0.0000625, 0.78, 0.35, 0.075, 2, 1.10, 0.10, 0.75, 500, '+62 8', 5,
   ARRAY['Jakarta', 'Surabaya', 'Bandung', 'Bekasi', 'Medan', 'Tangerang', 'Depok', 'Semarang', 'Makassar', 'Palembang', 'Bogor', 'Yogyakarta', 'Malang', 'Denpasar', 'Batam', 'Pekanbaru', 'Balikpapan'],
   ARRAY['Sukamaju', 'Mekarsari', 'Sukajadi', 'Sidomulyo', 'Sumberejo', 'Karanganyar', 'Mekarjaya', 'Sukamulya', 'Tanjung', 'Kebon Jeruk'],
   ARRAY['Jl. Merdeka', 'Jl. Sudirman', 'Jl. Diponegoro', 'Jl. Ahmad Yani', 'Jl. Gatot Subroto', 'Jl. Pahlawan', 'Jl. Kartini', 'Jl. Imam Bonjol', 'Jl. Veteran', 'Jl. Melati']),
  ('VN', 'Vietnam', 'VND', 'Asia/Ho_Chi_Minh', 0.10, '2016-08-08', 20, 0.0000400, 0.70, 0.55, 0.085, 3, 1.15, 0.22, 0.85, 1000, '+84 9', 6,
   ARRAY['Ho Chi Minh City', 'Hanoi', 'Da Nang', 'Hai Phong', 'Can Tho', 'Bien Hoa', 'Thu Dau Mot', 'Nha Trang', 'Hue', 'Vung Tau', 'Buon Ma Thuot', 'Vinh', 'Quy Nhon'],
   ARRAY['Phuong 1', 'Phuong 2', 'Phuong 3', 'Phuong 5', 'Phuong 7', 'Phuong 10', 'Phuong 12', 'Phuong Tan Phu', 'Phuong An Phu', 'Phuong Hoa Binh'],
   ARRAY['Nguyen Hue', 'Le Loi', 'Tran Hung Dao', 'Hai Ba Trung', 'Nguyen Trai', 'Le Duan', 'Pham Van Dong', 'Vo Van Kiet', 'Ly Thuong Kiet', 'Dien Bien Phu']),
  ('TH', 'Thailand', 'THB', 'Asia/Bangkok', 0.07, '2015-08-01', 15, 0.0285, 1.00, 0.40, 0.065, 3, 1.00, 0.28, 1.10, 1, '+66 8', 5,
   ARRAY['Bangkok', 'Nonthaburi', 'Samut Prakan', 'Chiang Mai', 'Chon Buri', 'Nakhon Ratchasima', 'Pathum Thani', 'Khon Kaen', 'Hat Yai', 'Udon Thani', 'Phuket', 'Rayong'],
   ARRAY['Nai Mueang', 'Ban Mai', 'Nong Bua', 'Bang Khen', 'Tha Sai', 'Ban Klang', 'Nong Prue', 'Bang Phut', 'Suthep', 'Talat'],
   ARRAY['Sukhumvit Rd', 'Phahonyothin Rd', 'Ratchadaphisek Rd', 'Rama IV Rd', 'Lat Phrao Rd', 'Phetkasem Rd', 'Mittraphap Rd', 'Charoen Krung Rd', 'Vibhavadi Rangsit Rd', 'Srinagarindra Rd']),
  ('PH', 'Philippines', 'PHP', 'Asia/Manila', 0.12, '2015-11-01', 14, 0.0172, 0.82, 0.60, 0.095, 3, 1.05, 0.14, 1.20, 1, '+63 9', 4,
   ARRAY['Quezon City', 'Manila', 'Davao City', 'Caloocan', 'Cebu City', 'Taguig', 'Pasig', 'Antipolo', 'Makati', 'Cagayan de Oro', 'Bacoor', 'Zamboanga City', 'Iloilo City', 'Paranaque'],
   ARRAY['Barangay Poblacion', 'Barangay San Isidro', 'Barangay San Jose', 'Barangay Santo Nino', 'Barangay San Antonio', 'Barangay Santa Cruz', 'Barangay San Roque', 'Barangay Bagong Silang', 'Barangay Maligaya', 'Barangay San Vicente'],
   ARRAY['Rizal St', 'Mabini St', 'Bonifacio St', 'Quezon Ave', 'Luna St', 'Del Pilar St', 'Burgos St', 'Aguinaldo Hwy', 'Magsaysay Blvd', 'Roxas Blvd']),
  ('MY', 'Malaysia', 'MYR', 'Asia/Kuala_Lumpur', 0.10, '2015-06-15', 11, 0.2250, 1.15, 0.20, 0.060, 4, 0.95, 0.30, 1.30, 0.1, '+60 1', 5,
   ARRAY['Kuala Lumpur', 'Petaling Jaya', 'Shah Alam', 'Johor Bahru', 'George Town', 'Ipoh', 'Subang Jaya', 'Klang', 'Kuching', 'Kota Kinabalu', 'Melaka', 'Seremban'],
   ARRAY['Taman Desa', 'Taman Melati', 'Taman Bukit Indah', 'Taman Sri Muda', 'Taman Maluri', 'Taman Tun Dr Ismail', 'Taman Connaught', 'Taman Sentosa', 'Taman Perling', 'Taman Universiti'],
   ARRAY['Jalan Ampang', 'Jalan Tun Razak', 'Jalan Sultan Ismail', 'Jalan Bukit Bintang', 'Jalan Merdeka', 'Jalan Besar', 'Jalan Kuching', 'Jalan Ipoh', 'Jalan Pudu', 'Jalan Gasing']),
  ('SG', 'Singapore', 'SGD', 'Asia/Singapore', 0.09, '2015-06-01', 6, 0.7450, 1.70, 0.03, 0.060, 4, 0.90, 0.48, 1.60, 0.1, '+65 9', 6,
   ARRAY['Singapore'],
   ARRAY['Tampines', 'Jurong West', 'Woodlands', 'Bedok', 'Sengkang', 'Hougang', 'Yishun', 'Ang Mo Kio', 'Punggol', 'Bukit Batok', 'Toa Payoh', 'Clementi'],
   ARRAY['Tampines Street 21', 'Jurong West Avenue 1', 'Woodlands Drive 14', 'Bedok North Road', 'Sengkang East Way', 'Hougang Avenue 8', 'Yishun Ring Road', 'Ang Mo Kio Avenue 3', 'Punggol Field', 'Bukit Batok Street 31']);

INSERT INTO markets (market_code, name, currency_code, timezone, vat_rate, launched_on)
SELECT market_code, name, currency_code, timezone, vat_rate, launched_on FROM seed.markets ORDER BY market_code;

-- User ids are handed out in sign-up order and markets take turns: of every
-- hundred consecutive ids, as many belong to a market as its share. slots lists
-- a market's positions in the hundred, so a user of a given market that exists
-- by a given day can be drawn without a join.
CREATE UNLOGGED TABLE seed.user_slots AS
SELECT (ROW_NUMBER() OVER (ORDER BY (j - 0.5) / m.share, m.market_code))::INT AS slot, m.market_code
FROM seed.markets AS m CROSS JOIN LATERAL GENERATE_SERIES(1, m.share) AS j;
ALTER TABLE seed.markets ADD COLUMN slots INT[];
UPDATE seed.markets AS m SET slots = (SELECT ARRAY_AGG(s.slot ORDER BY s.slot) FROM seed.user_slots AS s WHERE s.market_code = m.market_code);

-- A rate for every currency and day of the seeded year: a small random walk
-- around the usual level.
INSERT INTO exchange_rates (currency_code, rate_date, usd_rate)
SELECT currency_code, rate_date, (usd_rate * EXP(walk - AVG(walk) OVER (PARTITION BY currency_code)))::NUMERIC(18, 10)
FROM (
  SELECT m.currency_code, m.usd_rate, (p.year_start AT TIME ZONE m.timezone)::DATE + g AS rate_date,
         SUM(RANDOM_NORMAL(0, 0.0025)) OVER (PARTITION BY m.currency_code ORDER BY g) AS walk
  FROM seed.markets AS m CROSS JOIN seed.params AS p CROSS JOIN GENERATE_SERIES(0, 366) AS g
) AS w
ORDER BY currency_code, rate_date;

-- ----------------------------------------------------- delivery services
-- weight: how often buyers choose the service, among those of its kind.
CREATE UNLOGGED TABLE seed.channels (
  logistics_channel_id INT GENERATED ALWAYS AS IDENTITY, market_code TEXT, carrier_name TEXT, service_level TEXT,
  supports_cod BOOLEAN, is_platform_owned BOOLEAN, min_days INT, max_days INT, weight INT
);
INSERT INTO seed.channels (market_code, carrier_name, service_level, supports_cod, is_platform_owned, min_days, max_days, weight) VALUES
  ('ID', 'MPX Express', 'standard', TRUE, TRUE, 2, 5, 30), ('ID', 'J&T Express', 'standard', TRUE, FALSE, 2, 5, 22),
  ('ID', 'JNE', 'standard', TRUE, FALSE, 2, 6, 10), ('ID', 'SiCepat', 'standard', TRUE, FALSE, 2, 5, 10),
  ('ID', 'AnterAja', 'economy', TRUE, FALSE, 3, 8, 9), ('ID', 'Ninja Xpress', 'economy', TRUE, FALSE, 3, 8, 6),
  ('ID', 'JNE YES', 'express', FALSE, FALSE, 1, 2, 7), ('ID', 'GoSend', 'same_day', FALSE, FALSE, 0, 1, 4),
  ('ID', 'GrabExpress', 'same_day', FALSE, FALSE, 0, 1, 2), ('ID', 'MPX Global', 'cross_border', TRUE, TRUE, 7, 16, 100),
  ('VN', 'MPX Express', 'standard', TRUE, TRUE, 2, 4, 32), ('VN', 'Giao Hang Nhanh', 'standard', TRUE, FALSE, 2, 4, 18),
  ('VN', 'Giao Hang Tiet Kiem', 'economy', TRUE, FALSE, 3, 6, 16), ('VN', 'Viettel Post', 'standard', TRUE, FALSE, 2, 5, 12),
  ('VN', 'J&T Express', 'standard', TRUE, FALSE, 2, 4, 10), ('VN', 'Vietnam Post', 'economy', TRUE, FALSE, 3, 7, 4),
  ('VN', 'Ninja Van', 'express', TRUE, FALSE, 1, 2, 4), ('VN', 'Ahamove', 'same_day', FALSE, FALSE, 0, 1, 4),
  ('VN', 'MPX Global', 'cross_border', TRUE, TRUE, 6, 14, 100),
  ('TH', 'MPX Express', 'standard', TRUE, TRUE, 1, 3, 34), ('TH', 'Flash Express', 'standard', TRUE, FALSE, 1, 3, 22),
  ('TH', 'Kerry Express', 'standard', TRUE, FALSE, 1, 3, 14), ('TH', 'J&T Express', 'standard', TRUE, FALSE, 1, 3, 12),
  ('TH', 'Thailand Post', 'economy', TRUE, FALSE, 2, 5, 8), ('TH', 'Best Express', 'economy', TRUE, FALSE, 2, 5, 4),
  ('TH', 'Thailand Post EMS', 'express', FALSE, FALSE, 1, 2, 3), ('TH', 'Lalamove', 'same_day', FALSE, FALSE, 0, 1, 3),
  ('TH', 'MPX Global', 'cross_border', TRUE, TRUE, 6, 12, 100),
  ('PH', 'MPX Express', 'standard', TRUE, TRUE, 3, 7, 34), ('PH', 'J&T Express', 'standard', TRUE, FALSE, 3, 7, 26),
  ('PH', 'Flash Express', 'standard', TRUE, FALSE, 3, 7, 14), ('PH', 'LBC Express', 'express', TRUE, FALSE, 2, 4, 6),
  ('PH', 'Ninja Van', 'standard', TRUE, FALSE, 3, 8, 8), ('PH', 'XDE Logistics', 'economy', TRUE, FALSE, 4, 10, 8),
  ('PH', 'GrabExpress', 'same_day', FALSE, FALSE, 0, 1, 2), ('PH', 'Lalamove', 'same_day', FALSE, FALSE, 0, 1, 2),
  ('PH', 'MPX Global', 'cross_border', TRUE, TRUE, 8, 18, 100),
  ('MY', 'MPX Express', 'standard', TRUE, TRUE, 2, 4, 32), ('MY', 'J&T Express', 'standard', TRUE, FALSE, 2, 4, 24),
  ('MY', 'Pos Laju', 'standard', TRUE, FALSE, 2, 5, 12), ('MY', 'Ninja Van', 'standard', TRUE, FALSE, 2, 5, 10),
  ('MY', 'City-Link Express', 'economy', FALSE, FALSE, 3, 6, 6), ('MY', 'GDEX', 'economy', FALSE, FALSE, 3, 6, 5),
  ('MY', 'DHL eCommerce', 'express', TRUE, FALSE, 1, 3, 7), ('MY', 'Lalamove', 'same_day', FALSE, FALSE, 0, 1, 4),
  ('MY', 'MPX Global', 'cross_border', TRUE, TRUE, 6, 13, 100),
  ('SG', 'MPX Express', 'standard', TRUE, TRUE, 1, 3, 34), ('SG', 'Ninja Van', 'standard', TRUE, FALSE, 1, 3, 24),
  ('SG', 'J&T Express', 'standard', TRUE, FALSE, 1, 3, 16), ('SG', 'SingPost', 'economy', FALSE, FALSE, 2, 5, 8),
  ('SG', 'Qxpress', 'economy', FALSE, FALSE, 2, 4, 6), ('SG', 'uParcel', 'same_day', FALSE, FALSE, 0, 1, 6),
  ('SG', 'GrabExpress', 'same_day', FALSE, FALSE, 0, 1, 6), ('SG', 'MPX Global', 'cross_border', TRUE, TRUE, 5, 10, 100);

INSERT INTO logistics_channels (logistics_channel_id, market_code, carrier_name, service_level, supports_cod, is_platform_owned, min_days, max_days)
SELECT logistics_channel_id, market_code, carrier_name, service_level, supports_cod, is_platform_owned, min_days, max_days
FROM seed.channels ORDER BY logistics_channel_id;

-- One row per percent of weight, so that slot floor(random() * 100) draws a
-- service with the right probability. There is a set for local parcels and one
-- for local parcels paid on delivery; a cross-border shop always uses the
-- market's cross-border service.
CREATE UNLOGGED TABLE seed.channel_slots AS
SELECT market_code, is_cod, (ROW_NUMBER() OVER (PARTITION BY market_code, is_cod ORDER BY logistics_channel_id, g) - 1)::INT AS slot,
       COUNT(*) OVER (PARTITION BY market_code, is_cod)::INT AS n_slots,
       logistics_channel_id, service_level, min_days, max_days
FROM seed.channels CROSS JOIN (VALUES (FALSE), (TRUE)) AS c(is_cod) CROSS JOIN LATERAL GENERATE_SERIES(1, weight) AS g
WHERE service_level <> 'cross_border' AND (supports_cod OR NOT is_cod);

-- ------------------------------------------------------- payment methods
-- weight: percent of prepaid checkouts. timeout_hours: how long an unpaid
-- order waits before the system cancels it. never_paid: share of checkouts
-- with the method that are never paid.
CREATE UNLOGGED TABLE seed.pay_methods (
  payment_method_id INT GENERATED ALWAYS AS IDENTITY, market_code TEXT, method_type TEXT, name TEXT, fee_rate NUMERIC, weight INT
);
INSERT INTO seed.pay_methods (market_code, method_type, name, fee_rate, weight) VALUES
  ('ID', 'cod', 'Cash on Delivery', 0.0150, 0), ('ID', 'e_wallet', 'GoPay', 0.0200, 22), ('ID', 'e_wallet', 'OVO', 0.0200, 14),
  ('ID', 'e_wallet', 'DANA', 0.0150, 14), ('ID', 'bank_transfer', 'BCA Virtual Account', 0.0100, 18),
  ('ID', 'bank_transfer', 'Mandiri Virtual Account', 0.0100, 8), ('ID', 'bank_transfer', 'BRI Virtual Account', 0.0100, 8),
  ('ID', 'card', 'Credit or Debit Card', 0.0290, 8), ('ID', 'pay_later', 'Kredivo', 0.0300, 5), ('ID', 'pay_later', 'Akulaku', 0.0300, 3),
  ('VN', 'cod', 'Cash on Delivery', 0.0150, 0), ('VN', 'e_wallet', 'MoMo', 0.0200, 30), ('VN', 'e_wallet', 'ZaloPay', 0.0180, 18),
  ('VN', 'bank_transfer', 'VNPay QR', 0.0110, 20), ('VN', 'bank_transfer', 'Napas 247 Bank Transfer', 0.0100, 14),
  ('VN', 'card', 'Credit or Debit Card', 0.0270, 12), ('VN', 'pay_later', 'Fundiin', 0.0350, 3), ('VN', 'pay_later', 'Kredivo', 0.0350, 3),
  ('TH', 'cod', 'Cash on Delivery', 0.0150, 0), ('TH', 'bank_transfer', 'PromptPay', 0.0080, 32), ('TH', 'e_wallet', 'TrueMoney Wallet', 0.0200, 20),
  ('TH', 'e_wallet', 'Rabbit LINE Pay', 0.0200, 8), ('TH', 'bank_transfer', 'Mobile Banking', 0.0100, 16),
  ('TH', 'card', 'Credit or Debit Card', 0.0280, 18), ('TH', 'pay_later', 'Atome', 0.0350, 6),
  ('PH', 'cod', 'Cash on Delivery', 0.0200, 0), ('PH', 'e_wallet', 'GCash', 0.0200, 46), ('PH', 'e_wallet', 'Maya', 0.0200, 16),
  ('PH', 'card', 'Credit or Debit Card', 0.0300, 14), ('PH', 'bank_transfer', 'InstaPay Online Banking', 0.0120, 12),
  ('PH', 'pay_later', 'BillEase', 0.0350, 7), ('PH', 'pay_later', 'Atome', 0.0350, 5),
  ('MY', 'cod', 'Cash on Delivery', 0.0150, 0), ('MY', 'bank_transfer', 'FPX Online Banking', 0.0100, 30),
  ('MY', 'e_wallet', 'Touch ''n Go eWallet', 0.0150, 26), ('MY', 'e_wallet', 'GrabPay', 0.0180, 8), ('MY', 'e_wallet', 'Boost', 0.0150, 6),
  ('MY', 'card', 'Credit or Debit Card', 0.0250, 22), ('MY', 'pay_later', 'Atome', 0.0350, 8),
  ('SG', 'cod', 'Cash on Delivery', 0.0200, 0), ('SG', 'card', 'Credit or Debit Card', 0.0280, 42), ('SG', 'bank_transfer', 'PayNow', 0.0080, 26),
  ('SG', 'e_wallet', 'GrabPay', 0.0200, 14), ('SG', 'pay_later', 'Atome', 0.0350, 12), ('SG', 'e_wallet', 'DBS PayLah!', 0.0150, 6);

INSERT INTO payment_methods (payment_method_id, market_code, method_type, name, fee_rate)
SELECT payment_method_id, market_code, method_type, name, fee_rate FROM seed.pay_methods ORDER BY payment_method_id;

-- Slot 100 is cash on delivery; slots 0 to 99 the prepaid methods by weight.
CREATE UNLOGGED TABLE seed.pay_slots AS
SELECT market_code, (ROW_NUMBER() OVER (PARTITION BY market_code ORDER BY payment_method_id, g) - 1)::INT AS slot,
       payment_method_id, method_type, fee_rate
FROM seed.pay_methods CROSS JOIN LATERAL GENERATE_SERIES(1, weight) AS g
UNION ALL
SELECT market_code, 100, payment_method_id, method_type, fee_rate FROM seed.pay_methods WHERE method_type = 'cod';

-- ---------------------------------------------------- fulfilment centres
CREATE UNLOGGED TABLE seed.fcs (fulfilment_centre_id INT GENERATED ALWAYS AS IDENTITY, market_code TEXT, code TEXT, name TEXT, city TEXT);
INSERT INTO seed.fcs (market_code, code, name, city) VALUES
  ('ID', 'FC-ID-JKT', 'Greater Jakarta fulfilment centre', 'Bekasi'), ('ID', 'FC-ID-SBY', 'Surabaya fulfilment centre', 'Surabaya'),
  ('ID', 'FC-ID-MDN', 'Medan fulfilment centre', 'Medan'),
  ('VN', 'FC-VN-HCM', 'Ho Chi Minh City fulfilment centre', 'Ho Chi Minh City'), ('VN', 'FC-VN-HAN', 'Hanoi fulfilment centre', 'Hanoi'),
  ('TH', 'FC-TH-BKK', 'Bangkok fulfilment centre', 'Samut Prakan'), ('TH', 'FC-TH-CBI', 'Chon Buri fulfilment centre', 'Chon Buri'),
  ('PH', 'FC-PH-MNL', 'Metro Manila fulfilment centre', 'Taguig'), ('PH', 'FC-PH-CEB', 'Cebu fulfilment centre', 'Cebu City'),
  ('MY', 'FC-MY-SHA', 'Shah Alam fulfilment centre', 'Shah Alam'), ('MY', 'FC-MY-JHB', 'Johor Bahru fulfilment centre', 'Johor Bahru'),
  ('SG', 'FC-SG-SIN', 'Singapore fulfilment centre', 'Singapore');
INSERT INTO fulfilment_centres (fulfilment_centre_id, market_code, code, name, city)
SELECT fulfilment_centre_id, market_code, code, name, city FROM seed.fcs ORDER BY fulfilment_centre_id;

-- The working tables get statistics as they are built: without them the planner
-- guesses, and joins of a million rows turn into nested loops.
ANALYZE seed.markets, seed.user_slots, seed.channels, seed.channel_slots, seed.pay_slots, seed.fcs;
