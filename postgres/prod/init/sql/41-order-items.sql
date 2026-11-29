-- order_items, and the vouchers: vouchers, voucher_claims, order_vouchers.

SET work_mem = '128MB';

INSERT INTO order_items (order_item_id, order_id, product_id, variant_id, quantity, original_price, unit_price, price_source, campaign_id, ad_click_id,
                         live_session_id, created_at, updated_at)
SELECT i.order_item_id, i.order_id, i.product_id, i.variant_id, i.quantity, i.original_price, i.unit_price, i.price_source, i.campaign_id, a.ad_click_id,
       i.live_session_id, i.ordered_at, i.ordered_at
FROM seed.items AS i LEFT JOIN seed.item_ads AS a USING (order_item_id)
ORDER BY i.order_item_id;

INSERT INTO order_vouchers (order_voucher_id, order_id, voucher_id, discount_amount, funded_by, created_at)
SELECT order_voucher_id, order_id, voucher_id, discount_amount, funded_by, ordered_at FROM seed.order_vouchers ORDER BY order_voucher_id;

-- A voucher is claimed before it is used: the claim behind each use, made in
-- the two minutes before checkout, and for every eight of those one more by a
-- user who never used theirs.
CREATE UNLOGGED TABLE seed.claims AS
SELECT v.voucher_id, ov.user_id, 'used' AS status, GREATEST(v.starts_at, ov.ordered_at - INTERVAL '1 second' * (5 + 105 * RANDOM())) AS claimed_at, ov.ordered_at AS used_at
FROM seed.order_vouchers AS ov JOIN seed.vouchers AS v USING (voucher_id)
UNION ALL
SELECT DISTINCT ON (c.voucher_id, c.user_id) c.voucher_id, c.user_id, CASE WHEN c.ends_at <= c.seeded_at THEN 'expired' ELSE 'claimed' END, c.claimed_at, NULL
FROM (
  SELECT v.voucher_id, v.ends_at, p.seeded_at, x.claimed_at,
         100 * FLOOR(x.u_user * d.n_users_before / 100)::BIGINT + m.slots[1 + FLOOR(x.u_slot * m.share)::INT] AS user_id
  FROM (SELECT voucher_id, COUNT(*) AS n_used FROM seed.order_vouchers GROUP BY voucher_id) AS n
  JOIN seed.vouchers AS v USING (voucher_id)
  JOIN seed.markets AS m USING (market_code)
  JOIN (SELECT market_code, MIN(day_start) AS day0 FROM seed.days GROUP BY market_code) AS d0 USING (market_code)
  CROSS JOIN seed.params AS p
  CROSS JOIN LATERAL GENERATE_SERIES(1, 1 + ROUND(n.n_used * 0.12)::INT) AS g
  CROSS JOIN LATERAL (
    SELECT GREATEST(v.starts_at, d0.day0) + (LEAST(v.ends_at, p.seeded_at) - GREATEST(v.starts_at, d0.day0)) * RANDOM() AS claimed_at, RANDOM() AS u_user, RANDOM() AS u_slot WHERE g > 0
  ) AS x
  JOIN seed.days AS d ON d.market_code = v.market_code AND d.day_no = FLOOR(EXTRACT(EPOCH FROM x.claimed_at - d0.day0) / 86400)::INT
) AS c
WHERE NOT EXISTS (SELECT 1 FROM seed.order_vouchers AS ov WHERE ov.voucher_id = c.voucher_id AND ov.user_id = c.user_id);

INSERT INTO voucher_claims (voucher_claim_id, voucher_id, user_id, status, claimed_at, used_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY claimed_at, voucher_id, user_id), voucher_id, user_id, status, claimed_at, used_at, COALESCE(used_at, claimed_at)
FROM seed.claims;

-- A voucher can be claimed a round number of times, comfortably more than it has been.
INSERT INTO vouchers (voucher_id, market_code, issuer_type, shop_id, code, voucher_type, discount_value, max_discount_amount, min_spend, total_quantity,
                      claimed_count, used_count, starts_at, ends_at, created_at, updated_at)
SELECT v.voucher_id, v.market_code, v.issuer_type, v.shop_id, v.code, v.voucher_type, v.discount_value, v.max_discount_amount, v.min_spend,
       GREATEST(CASE WHEN v.shop_id IS NULL THEN 1000 ELSE 50 END, CEIL(COALESCE(c.n_claimed, 0) * (1.3 + 2 * seed.h(v.voucher_id, 51)) / 50.0) * 50)::INT,
       COALESCE(c.n_claimed, 0), COALESCE(c.n_used, 0), v.starts_at, v.ends_at, v.created_at, GREATEST(v.created_at, c.last_at)
FROM seed.vouchers AS v
LEFT JOIN (SELECT voucher_id, COUNT(*) AS n_claimed, COUNT(used_at) AS n_used, MAX(COALESCE(used_at, claimed_at)) AS last_at FROM seed.claims GROUP BY voucher_id) AS c USING (voucher_id)
ORDER BY v.voucher_id;
