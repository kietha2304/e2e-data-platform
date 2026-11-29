-- shops, last of all, because a shop row carries what the other tables add
-- up to: its wallet and ad credit balances, its rating and its followers.

CREATE UNLOGGED TABLE seed.shop_names (market_code TEXT, first_words TEXT[], second_words TEXT[], endings TEXT[]);
INSERT INTO seed.shop_names VALUES
  ('ID', ARRAY['Toko', 'Sumber', 'Gudang', 'Rumah', 'Pusat', 'Griya'], ARRAY['Berkah', 'Jaya', 'Makmur', 'Sentosa', 'Abadi', 'Mulia', 'Sejahtera', 'Bahagia', 'Rejeki', 'Lestari'], ARRAY[' Store', ' Official', ' Grosir', ' Collection', '', ' ID']),
  ('VN', ARRAY['Shop', 'Tiem', 'Cua Hang', 'Nha', 'Kho', 'Tap Hoa'], ARRAY['Minh Anh', 'Thanh Tam', 'Hoa Mai', 'An Nhien', 'Bao Ngoc', 'Gia Huy', 'Kim Ngan', 'Phuc Loc', 'Hong Phat', 'Tuan Kiet'], ARRAY[' Store', ' Official', '', ' Boutique', ' VN', ' Gia Si']),
  ('TH', ARRAY['Baan', 'Ran', 'Siam', 'Thai', 'Chiang', 'Krung'], ARRAY['Sabai', 'Suay', 'Aroi', 'Dee Dee', 'Mongkol', 'Charoen', 'Rung Rueang', 'Jai Dee', 'Thong', 'Sawasdee'], ARRAY[' Shop', ' Store', ' Official', ' Mart', '', ' TH']),
  ('PH', ARRAY['Pinoy', 'Manila', 'Cebu', 'Mabuhay', 'Kabayan', 'Tindahan'], ARRAY['Deals', 'Finds', 'Essentials', 'Trading', 'Bazaar', 'Depot', 'Suki', 'Budget', 'Pasalubong', 'Barkada'], ARRAY[' Online Shop', ' Store', ' PH', ' Official', '', ' Hub']),
  ('MY', ARRAY['Kedai', 'Pusat', 'Gedung', 'Butik', 'Rumah', 'Warisan'], ARRAY['Murah', 'Selamat', 'Maju', 'Bintang', 'Seri', 'Indah', 'Harmoni', 'Rakyat', 'Mewah', 'Sinar'], ARRAY[' Store', ' Enterprise', ' Trading', ' Mart', '', ' MY']),
  ('SG', ARRAY['Lion City', 'Merlion', 'Orchard', 'Marina', 'Raffles', 'Katong'], ARRAY['Finds', 'Trading', 'Collective', 'Mart', 'Supply', 'Living', 'Select', 'Goods', 'Corner', 'Depot'], ARRAY[' SG', ' Store', ' Official', ' Pte Ltd', '', ' Online']);

INSERT INTO shops (shop_id, owner_user_id, market_code, shop_name, shop_type, status, is_cross_border, ships_from_country, fulfilment_type, in_free_shipping_programme,
                   in_cashback_programme, rating_average, rating_count, follower_count, wallet_balance, ad_credit_balance, joined_at, created_at, updated_at)
SELECT s.shop_id, s.owner_user_id, s.market_code,
       -- A mall shop is a brand's official store; a cross-border shop names itself in English.
       CASE WHEN s.shop_type = 'mall' THEN b.name || ' Official Store'
            WHEN s.is_cross_border THEN (ARRAY['Global', 'Asia', 'Orient', 'Pacific', 'Direct', 'Factory'])[1 + FLOOR(s.u_name * 6)::INT] || ' '
                                        || (ARRAY['Outlet', 'Trading', 'Export', 'Wholesale', 'Supply', 'Mall'])[1 + (s.shop_id % 6)::INT] || ' ' || s.shop_id % 1000
            ELSE n.first_words[1 + FLOOR(s.u_name * 6)::INT] || ' ' || n.second_words[1 + (s.shop_id % 10)::INT] || n.endings[1 + (s.shop_id / 10 % 6)::INT]
                 || CASE WHEN s.shop_id % 3 = 0 THEN ' ' || (10 + s.shop_id % 90) ELSE '' END END,
       s.shop_type, s.status, s.is_cross_border, s.ships_from_country, CASE WHEN s.fulfilment_centre_id IS NOT NULL THEN 'platform' ELSE 'seller' END,
       s.in_free_shipping_programme, s.in_cashback_programme, r.rating_average, COALESCE(r.rating_count, 0), COALESCE(f.followers, 0),
       COALESCE(w.balance, 0), COALESCE(a.balance, 0), s.joined_at, s.joined_at,
       GREATEST(s.joined_at, CASE WHEN s.status <> 'pending_review' THEN s.verified_at END, s.ended_at, w.last_at, a.last_at, r.last_at, f.last_at)
FROM seed.shops AS s
JOIN seed.shop_names AS n USING (market_code)
LEFT JOIN brands AS b USING (brand_id)
LEFT JOIN (SELECT shop_id, ROUND(AVG(rating), 2) AS rating_average, COUNT(*) AS rating_count, MAX(created_at) AS last_at
           FROM product_reviews WHERE status = 'published' GROUP BY shop_id) AS r USING (shop_id)
LEFT JOIN (SELECT shop_id, COUNT(*) FILTER (WHERE is_active) AS followers, MAX(updated_at) AS last_at FROM shop_follows GROUP BY shop_id) AS f USING (shop_id)
LEFT JOIN (SELECT shop_id, SUM(amount) AS balance, MAX(created_at) AS last_at FROM shop_wallet_transactions GROUP BY shop_id) AS w USING (shop_id)
LEFT JOIN (SELECT shop_id, SUM(amount) AS balance, MAX(created_at) AS last_at FROM ad_credit_transactions GROUP BY shop_id) AS a USING (shop_id)
ORDER BY s.shop_id;
