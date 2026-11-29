-- coin_transactions, users and user_addresses.

-- ------------------------------------------------------------------- coins
-- To the coins earned and spent on orders (30-money.sql) come those given for
-- a review with photos or a video, and the coins of users who have been away for three
-- months, which expire.
INSERT INTO seed.coin_events (user_id, transaction_type, coins, order_id, created_at)
SELECT r.user_id, 'earned_review', 10, i.order_id, r.created_at
FROM seed.reviews AS r JOIN seed.items AS i USING (order_item_id)
WHERE r.u_media < CASE WHEN r.rating = 5 THEN 0.24 WHEN r.rating <= 2 THEN 0.20 ELSE 0.10 END;

INSERT INTO seed.coin_events (user_id, transaction_type, coins, order_id, created_at)
SELECT b.user_id, 'expired', -b.balance, NULL, b.last_at + INTERVAL '90 days'
FROM (SELECT user_id, SUM(coins) AS balance, MAX(created_at) AS last_at FROM seed.coin_events GROUP BY user_id) AS b CROSS JOIN seed.params AS p
WHERE b.balance > 0 AND b.last_at + INTERVAL '90 days' <= p.seeded_at;

INSERT INTO coin_transactions (coin_transaction_id, user_id, transaction_type, coins, order_id, created_at)
SELECT ROW_NUMBER() OVER (ORDER BY created_at, user_id, coins DESC), user_id, transaction_type, coins, order_id, created_at FROM seed.coin_events;

-- ------------------------------------------------------------------- users
-- Names by market, in four pools each so that given and family names of one
-- community go together. family_first: the family name is written first.
CREATE UNLOGGED TABLE seed.name_pools (market_code TEXT, pool_no INT, family_first BOOLEAN, given TEXT[], family TEXT[]);
INSERT INTO seed.name_pools VALUES
  ('ID', 0, FALSE, ARRAY['Budi', 'Agus', 'Eko', 'Joko', 'Bayu', 'Yoga', 'Fajar', 'Rizky', 'Dimas', 'Andi'], ARRAY['Santoso', 'Wijaya', 'Saputra', 'Pratama', 'Hidayat', 'Susanto', 'Setiawan', 'Nugroho', 'Wibowo', 'Purnomo']),
  ('ID', 1, FALSE, ARRAY['Siti', 'Dewi', 'Putri', 'Sri', 'Wulan', 'Indah', 'Rina', 'Ayu', 'Dian', 'Fitri'], ARRAY['Rahayu', 'Lestari', 'Wulandari', 'Kusuma', 'Utami', 'Permata', 'Handayani', 'Anggraini', 'Puspita', 'Maharani']),
  ('ID', 2, FALSE, ARRAY['Rudi', 'Hendra', 'Ahmad', 'Irfan', 'Reza', 'Taufik', 'Arif', 'Yusuf', 'Ilham', 'Fikri'], ARRAY['Siregar', 'Nasution', 'Gunawan', 'Halim', 'Putra', 'Harahap', 'Simanjuntak', 'Tanjung', 'Lubis', 'Hakim']),
  ('ID', 3, FALSE, ARRAY['Maya', 'Nur', 'Lina', 'Yuni', 'Ratna', 'Mega', 'Citra', 'Novi', 'Tari', 'Anisa'], ARRAY['Sari', 'Wati', 'Safitri', 'Permana', 'Kurniawan', 'Hartono', 'Suryadi', 'Ramadhan', 'Firmansyah', 'Maulana']),
  ('VN', 0, TRUE, ARRAY['Minh', 'Tuan', 'Hung', 'Nam', 'Quang', 'Duc', 'Son', 'Khanh', 'Long', 'Hieu'], ARRAY['Nguyen', 'Tran', 'Le', 'Pham', 'Hoang', 'Huynh', 'Phan', 'Vu', 'Vo', 'Dang']),
  ('VN', 1, TRUE, ARRAY['Linh', 'Huong', 'Thao', 'Lan', 'Mai', 'Phuong', 'Trang', 'Hoa', 'Ngoc', 'Thu'], ARRAY['Nguyen', 'Tran', 'Le', 'Pham', 'Bui', 'Do', 'Ho', 'Ngo', 'Duong', 'Ly']),
  ('VN', 2, TRUE, ARRAY['Anh', 'Binh', 'Cuong', 'Dung', 'Hai', 'Khoa', 'Phuc', 'Thanh', 'Tri', 'Vinh'], ARRAY['Nguyen', 'Tran', 'Le', 'Hoang', 'Phan', 'Vu', 'Dang', 'Bui', 'Do', 'Truong']),
  ('VN', 3, TRUE, ARRAY['Vy', 'Yen', 'Nhi', 'My', 'Quynh', 'Tam', 'Thuy', 'Van', 'Xuan', 'Diep'], ARRAY['Nguyen', 'Tran', 'Pham', 'Huynh', 'Vo', 'Ngo', 'Duong', 'Ly', 'Dinh', 'Trinh']),
  ('TH', 0, FALSE, ARRAY['Somchai', 'Somsak', 'Wichai', 'Chaiwat', 'Nattapong', 'Krit', 'Thanakorn', 'Narong', 'Kittipong', 'Anan'], ARRAY['Saetang', 'Srisuk', 'Wongsakul', 'Boonmee', 'Thongchai', 'Jaidee', 'Phromma', 'Saelim', 'Thongdee', 'Suksawat']),
  ('TH', 1, FALSE, ARRAY['Siriporn', 'Kanya', 'Supaporn', 'Malee', 'Anong', 'Pim', 'Ploy', 'Arisa', 'Suda', 'Pornthip'], ARRAY['Chaiyaporn', 'Suwannarat', 'Rattanakorn', 'Sukprasert', 'Kaewmanee', 'Intharasuwan', 'Panyawan', 'Srisawat', 'Boonyarat', 'Wongsuwan']),
  ('TH', 2, FALSE, ARRAY['Prasit', 'Surachai', 'Weerapong', 'Pongsakorn', 'Tanawat', 'Sarawut', 'Apichat', 'Chanon', 'Nopparat', 'Teerapat'], ARRAY['Saetang', 'Boonmee', 'Jaidee', 'Phromma', 'Thongdee', 'Kaewmanee', 'Srisuk', 'Saelim', 'Chaiyaporn', 'Wongsakul']),
  ('TH', 3, FALSE, ARRAY['Benjamas', 'Chanida', 'Duangjai', 'Kamonwan', 'Nattaya', 'Orawan', 'Ratchanee', 'Sasithorn', 'Thanyarat', 'Wanida'], ARRAY['Suwannarat', 'Sukprasert', 'Rattanakorn', 'Intharasuwan', 'Panyawan', 'Srisawat', 'Boonyarat', 'Wongsuwan', 'Thongchai', 'Suksawat']),
  ('PH', 0, FALSE, ARRAY['Jose', 'Juan', 'Mark', 'Michael', 'Ramon', 'Paolo', 'Rodel', 'Jerome', 'Christian', 'Daniel'], ARRAY['Santos', 'Reyes', 'Cruz', 'Bautista', 'Ocampo', 'Garcia', 'Mendoza', 'Torres', 'Flores', 'Villanueva']),
  ('PH', 1, FALSE, ARRAY['Maria', 'Angelica', 'Jennifer', 'Kristine', 'Liza', 'Carmela', 'Grace', 'Joy', 'Rhea', 'Lovely'], ARRAY['Ramos', 'Aquino', 'Castillo', 'De Leon', 'Dela Cruz', 'Gonzales', 'Navarro', 'Domingo', 'Salvador', 'Mercado']),
  ('PH', 2, FALSE, ARRAY['John Paul', 'Angelo', 'Joshua', 'Kenneth', 'Ronald', 'Jayson', 'Arnel', 'Dennis', 'Ferdinand', 'Noel'], ARRAY['Santos', 'Cruz', 'Garcia', 'Torres', 'Villanueva', 'Aquino', 'De Leon', 'Gonzales', 'Domingo', 'Pascual']),
  ('PH', 3, FALSE, ARRAY['Mary Grace', 'Jasmine', 'Princess', 'Rose Ann', 'Catherine', 'Michelle', 'Sheila', 'Aileen', 'Jocelyn', 'Nicole'], ARRAY['Reyes', 'Bautista', 'Mendoza', 'Flores', 'Ramos', 'Castillo', 'Dela Cruz', 'Navarro', 'Salvador', 'Aguilar']),
  ('MY', 0, FALSE, ARRAY['Ahmad', 'Muhammad', 'Farid', 'Hafiz', 'Azlan', 'Faizal', 'Syafiq', 'Amir', 'Zulkifli', 'Hakim'], ARRAY['bin Abdullah', 'bin Ismail', 'bin Rahman', 'bin Hassan', 'bin Ibrahim', 'bin Yusof', 'bin Othman', 'bin Ahmad', 'bin Omar', 'bin Hamzah']),
  ('MY', 1, FALSE, ARRAY['Nurul', 'Siti', 'Aisyah', 'Amirah', 'Farah', 'Nadia', 'Zarina', 'Hidayah', 'Liyana', 'Syazwani'], ARRAY['binti Abdullah', 'binti Ismail', 'binti Rahman', 'binti Hassan', 'binti Ibrahim', 'binti Yusof', 'binti Othman', 'binti Ahmad', 'binti Omar', 'binti Hamzah']),
  ('MY', 2, TRUE, ARRAY['Wei Jie', 'Mei Ling', 'Jia Hui', 'Li Ting', 'Chee Keong', 'Kok Wai', 'Siew Ling', 'Yee Ling', 'Jun Hao', 'Xin Yi'], ARRAY['Tan', 'Lim', 'Lee', 'Wong', 'Ng', 'Chong', 'Chan', 'Low', 'Yap', 'Teoh']),
  ('MY', 3, FALSE, ARRAY['Kumar', 'Priya', 'Arun', 'Kavitha', 'Suresh', 'Devi', 'Ganesh', 'Shanti', 'Vijay', 'Anitha'], ARRAY['Krishnan', 'Pillai', 'Nair', 'Subramaniam', 'Rajan', 'Muthu', 'Raman', 'Naidu', 'Govindasamy', 'Maniam']),
  ('SG', 0, TRUE, ARRAY['Wei Ming', 'Jia Hui', 'Zhi Hao', 'Xin Yi', 'Jun Wei', 'Hui Min', 'Kai Xin', 'Yi Ling', 'Jia Jun', 'Shu Ting'], ARRAY['Tan', 'Lim', 'Lee', 'Ng', 'Ong', 'Wong', 'Goh', 'Chua', 'Koh', 'Teo']),
  ('SG', 1, FALSE, ARRAY['Daniel', 'Rachel', 'Benjamin', 'Amanda', 'Ryan', 'Nicole', 'Joshua', 'Sarah', 'Ethan', 'Chloe'], ARRAY['Tan', 'Lim', 'Lee', 'Ng', 'Ong', 'Wong', 'Chan', 'Yeo', 'Sim', 'Ho']),
  ('SG', 2, FALSE, ARRAY['Muhammad', 'Nur', 'Ahmad', 'Siti', 'Irfan', 'Aisyah', 'Hakim', 'Farah', 'Danial', 'Syahirah'], ARRAY['bin Abdullah', 'binte Rahman', 'bin Ismail', 'binte Hassan', 'bin Osman', 'binte Ahmad', 'bin Salleh', 'binte Yusof', 'bin Hamid', 'binte Ali']),
  ('SG', 3, FALSE, ARRAY['Arjun', 'Priya', 'Rajesh', 'Lakshmi', 'Vikram', 'Anjali', 'Suresh', 'Divya', 'Karthik', 'Meera'], ARRAY['Pillai', 'Nair', 'Menon', 'Rao', 'Singh', 'Naidu', 'Krishnan', 'Raj', 'Sharma', 'Kumar']);

CREATE UNLOGGED TABLE seed.user_names AS
SELECT u.user_id, k.market_code, u.created_at, n.given[x.g] AS given, n.family[x.f] AS family,
       CASE WHEN n.family_first THEN n.family[x.f] || ' ' || n.given[x.g] ELSE n.given[x.g] || ' ' || n.family[x.f] END AS full_name,
       m.dial || LPAD((seed.h(u.user_id, 4) * 1000000000)::BIGINT::TEXT, 9, '0') AS phone
FROM seed.users AS u
JOIN seed.user_slots AS k ON k.slot = 1 + (u.user_id - 1) % 100
JOIN seed.markets AS m ON m.market_code = k.market_code
JOIN seed.name_pools AS n ON n.market_code = k.market_code AND n.pool_no = (u.user_id / 100) % 4
CROSS JOIN LATERAL (SELECT 1 + FLOOR(seed.h(u.user_id, 1) * 10)::INT AS g, 1 + FLOOR(seed.h(u.user_id, 2) * 10)::INT AS f) AS x;
ANALYZE seed.user_names;

-- A user who asked for deletion keeps the row but loses the personal data.
INSERT INTO users (user_id, market_code, username, email, phone, full_name, signup_platform, signup_source, status, is_seller, coin_balance, created_at, updated_at)
SELECT u.user_id, u.market_code,
       CASE WHEN x.status = 'deleted' THEN 'deleted_' || u.user_id ELSE x.handle END,
       CASE WHEN x.status = 'deleted' THEN 'deleted_' || u.user_id || '@deleted.invalid' ELSE x.handle || '@example.' || (ARRAY['com', 'net', 'org'])[1 + (u.user_id % 3)::INT] END,
       CASE WHEN x.status <> 'deleted' AND seed.h(u.user_id, 5) < 0.92 THEN u.phone END,
       CASE WHEN x.status = 'deleted' THEN 'Deleted user' ELSE u.full_name END,
       CASE WHEN seed.h(u.user_id, 6) < m.ios_share THEN 'ios' WHEN seed.h(u.user_id, 6) < m.ios_share + 0.14 THEN 'web' ELSE 'android' END,
       CASE WHEN seed.h(u.user_id, 7) < 0.52 THEN 'organic' WHEN seed.h(u.user_id, 7) < 0.74 THEN 'paid_ads' WHEN seed.h(u.user_id, 7) < 0.90 THEN 'referral' ELSE 'affiliate' END,
       x.status, s.owner_user_id IS NOT NULL, COALESCE(c.balance, 0), u.created_at,
       GREATEST(u.created_at, c.last_at, CASE WHEN x.status <> 'active' THEN u.created_at + (p.seeded_at - u.created_at) * (0.5 + 0.5 * seed.h(u.user_id, 9)) END)
FROM seed.user_names AS u
JOIN seed.markets AS m USING (market_code)
CROSS JOIN seed.params AS p
LEFT JOIN (SELECT DISTINCT owner_user_id FROM seed.shops) AS s ON s.owner_user_id = u.user_id
LEFT JOIN (SELECT user_id, SUM(coins)::INT AS balance, MAX(created_at) AS last_at FROM seed.coin_events GROUP BY user_id) AS c USING (user_id)
LEFT JOIN (SELECT user_id, MAX(ordered_at) AS last_at FROM seed.checkouts GROUP BY user_id) AS o USING (user_id)
CROSS JOIN LATERAL (
  SELECT LOWER(REPLACE(u.given, ' ', '')) || (ARRAY['.', '_', ''])[1 + (u.user_id % 3)::INT] || LOWER(REPLACE(REPLACE(u.family, 'bin ', ''), ' ', '')) || u.user_id AS handle,
         -- Only accounts that have gone quiet are suspended or deleted; sellers are neither.
         CASE WHEN s.owner_user_id IS NOT NULL OR COALESCE(o.last_at, u.created_at) > p.seeded_at - INTERVAL '45 days' THEN 'active'
              WHEN seed.h(u.user_id, 8) < 0.012 THEN 'suspended' WHEN seed.h(u.user_id, 8) < 0.045 THEN 'deleted' ELSE 'active' END AS status
) AS x
ORDER BY u.user_id;

-- Every user has a default address, whose id is the user's own. Three in ten
-- added a second one; 20-lifecycle.sql computes the same ids when it ships an
-- order there. Both are saved within three minutes of signing up, before the
-- first order can be placed.
INSERT INTO user_addresses (address_id, user_id, label, recipient_name, phone, line1, district, city, postal_code, market_code, is_default, created_at, updated_at)
SELECT a.address_id, a.user_id, a.label, a.full_name, a.phone,
       CASE a.market_code WHEN 'SG' THEN 'Blk ' || (100 + x.house * 3) || ' ' || x.street || ' #' || LPAD((2 + x.house % 14)::TEXT, 2, '0') || '-' || (100 + x.house)
                          WHEN 'ID' THEN x.street || ' No. ' || x.house
                          WHEN 'MY' THEN x.house || ', ' || x.street
                          ELSE x.house || ' ' || x.street END,
       m.districts[1 + FLOOR(seed.h(a.address_id, 23) * CARDINALITY(m.districts))::INT], seed.city_of(a.address_id, m.cities),
       LPAD((seed.h(a.address_id, 24) * POWER(10, m.postal_digits))::BIGINT::TEXT, m.postal_digits, '1'), a.market_code, a.is_default, a.created_at, a.created_at
FROM (
  SELECT u.user_id AS address_id, u.user_id, 'home' AS label, u.full_name, u.phone, u.market_code, TRUE AS is_default,
         u.created_at + INTERVAL '1 second' * (30 + 60 * seed.h(u.user_id, 21)) AS created_at
  FROM seed.user_names AS u
  UNION ALL
  SELECT p.n_users + (u.user_id / 10) * 3 + u.user_id % 10 + 1, u.user_id, CASE WHEN seed.h(u.user_id, 22) < 0.7 THEN 'office' ELSE 'other' END, u.full_name, u.phone, u.market_code, FALSE,
         u.created_at + INTERVAL '1 second' * (100 + 70 * seed.h(u.user_id, 21))
  FROM seed.user_names AS u CROSS JOIN seed.params AS p
  WHERE u.user_id % 10 < 3
) AS a
JOIN seed.markets AS m USING (market_code)
CROSS JOIN LATERAL (SELECT 1 + FLOOR(seed.h(a.address_id, 25) * 220)::INT AS house, m.streets[1 + FLOOR(seed.h(a.address_id, 26) * CARDINALITY(m.streets))::INT] AS street) AS x
ORDER BY a.address_id;
