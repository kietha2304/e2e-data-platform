-- product_reviews, chat_conversations, support_tickets, shop_penalty_points,
-- affiliates, affiliate_conversions and shop_follows. None of them needs the
-- money on the orders, so this runs beside 30-money.sql.

-- About a quarter of the lines of completed orders are reviewed, within two
-- weeks. Most ratings are 4 or 5; a shop that ships late, a slow parcel or a
-- return costs stars, and some shops and products are simply better liked.
CREATE UNLOGGED TABLE seed.reviews AS
SELECT ROW_NUMBER() OVER (ORDER BY r.created_at, r.order_item_id) AS review_id, r.*,
       CASE WHEN r.score < 0.035 THEN 1 WHEN r.score < 0.075 THEN 2 WHEN r.score < 0.16 THEN 3 WHEN r.score < 0.40 THEN 4 ELSE 5 END AS rating
FROM (
  SELECT i.order_item_id, i.product_id, i.shop_id, i.user_id, o.shop_type, p.seeded_at,
         o.completed_at + INTERVAL '1 hour' * (0.2 + 330 * POWER(x.u_when, 2.5)) AS created_at,
         x.u_score + (seed.h(i.shop_id, 31) - 0.5) * 0.25 + (seed.h(i.product_id, 32) - 0.5) * 0.2
           - CASE WHEN o.shipped_late THEN 0.17 ELSE 0 END - CASE WHEN o.transit_days > 7 THEN 0.08 ELSE 0 END - CASE WHEN o.has_return THEN 0.30 ELSE 0 END AS score,
         x.u_text, x.u_media, x.u_status, x.u_reply, x.u_reply_when
  FROM seed.items AS i
  JOIN seed.orders AS o USING (order_id)
  CROSS JOIN seed.params AS p
  CROSS JOIN LATERAL (SELECT RANDOM() AS u_pick, RANDOM() AS u_when, RANDOM() AS u_score, RANDOM() AS u_text, RANDOM() AS u_media, RANDOM() AS u_status,
                             RANDOM() AS u_reply, RANDOM() AS u_reply_when WHERE i.order_item_id > 0) AS x
  WHERE o.status = 'completed' AND x.u_pick < 0.235
) AS r
WHERE r.created_at <= r.seeded_at;
ANALYZE seed.reviews;

INSERT INTO product_reviews (review_id, order_item_id, product_id, shop_id, user_id, rating, comment, has_media, status, seller_replied_at, created_at, updated_at)
SELECT r.review_id, r.order_item_id, r.product_id, r.shop_id, r.user_id, r.rating,
       -- Four reviews in ten are stars only.
       CASE WHEN r.u_text < 0.6 THEN
         (ARRAY[ARRAY['Arrived broken and the seller did not answer.', 'Not the item in the photos. Very disappointed.', 'Fake product, do not buy.'],
                ARRAY['Quality is poor for the price.', 'Took too long to arrive and the box was dented.', 'Smaller than described.'],
                ARRAY['It is okay, nothing special.', 'Works, but the packaging could be better.', 'Average quality, fair price.'],
                ARRAY['Good product, delivery was a bit slow.', 'As described. Happy with it.', 'Good value for money.'],
                ARRAY['Fast delivery, well packed, exactly as described!', 'Great quality, will order again.', 'Seller was helpful and the item is perfect.']])[r.rating][1 + FLOOR(r.u_text / 0.6 * 3)::INT] END,
       r.u_media < CASE WHEN r.rating = 5 THEN 0.24 WHEN r.rating <= 2 THEN 0.20 ELSE 0.10 END,
       CASE WHEN r.u_status < 0.015 THEN 'hidden' ELSE 'published' END,
       -- Mall and preferred shops answer most reviews, and every shop answers bad ones more often.
       CASE WHEN r.u_reply < CASE r.shop_type WHEN 'mall' THEN 0.60 WHEN 'preferred' THEN 0.45 ELSE 0.12 END + CASE WHEN r.rating <= 2 THEN 0.25 ELSE 0 END
                 AND r.created_at + INTERVAL '1 hour' * (0.5 + 70 * r.u_reply_when) <= r.seeded_at
            THEN r.created_at + INTERVAL '1 hour' * (0.5 + 70 * r.u_reply_when) END,
       r.created_at,
       CASE WHEN r.u_reply < CASE r.shop_type WHEN 'mall' THEN 0.60 WHEN 'preferred' THEN 0.45 ELSE 0.12 END + CASE WHEN r.rating <= 2 THEN 0.25 ELSE 0 END
                 AND r.created_at + INTERVAL '1 hour' * (0.5 + 70 * r.u_reply_when) <= r.seeded_at
            THEN r.created_at + INTERVAL '1 hour' * (0.5 + 70 * r.u_reply_when) ELSE r.created_at END
FROM seed.reviews AS r
ORDER BY r.review_id;

-- Buyers write to shops before buying (6% of orders, with no order to point
-- to yet) and about an order afterwards (7%). Mall and preferred shops answer
-- within minutes; a standard shop takes anything from minutes to a day, and
-- leaves one chat in eight unanswered.
INSERT INTO chat_conversations (conversation_id, user_id, shop_id, order_id, buyer_messages, shop_messages, first_response_seconds, is_auto_replied,
                                started_at, last_message_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY c.started_at, c.user_id), c.user_id, c.shop_id, c.order_id, c.buyer_messages,
       CASE WHEN c.answered THEN GREATEST(1, ROUND(c.buyer_messages * (0.6 + 0.8 * c.u_length)))::INT ELSE 0 END,
       CASE WHEN c.answered THEN c.response_seconds END, c.auto_reply, c.started_at, c.last_message_at, c.last_message_at
FROM (
  SELECT r.user_id, r.shop_id, r.order_id, r.seeded_at, r.u_length, r.started_at, r.buyer_messages, r.response_seconds, r.auto_reply,
         -- A chat the shop has not had time to answer yet counts as unanswered.
         r.answered AND r.started_at + INTERVAL '1 second' * r.response_seconds <= r.seeded_at AS answered,
         LEAST(r.seeded_at, r.started_at + INTERVAL '1 second' * (CASE WHEN r.answered THEN r.response_seconds ELSE 0 END + 30 + 1800 * r.u_length * r.buyer_messages)) AS last_message_at
  FROM (
    SELECT o.user_id, o.shop_id, k.order_id, p.seeded_at, x.u_length,
           -- Before the order: within two days of it, and after the buyer signed up and the shop opened.
           CASE WHEN k.before THEN GREATEST(u.created_at + INTERVAL '1 minute', s.active_from, o.ordered_at - INTERVAL '1 second' * (300 + 170000 * POWER(x.u_when, 3)))
                ELSE o.ordered_at + (LEAST(p.seeded_at, COALESCE(o.completed_at, o.cancelled_at, p.seeded_at) + INTERVAL '48 hours') - o.ordered_at) * x.u_when END AS started_at,
           1 + FLOOR(POWER(x.u_messages, 2) * 6)::INT AS buyer_messages,
           GREATEST(5, s.chat_seconds * EXP(RANDOM_NORMAL(0, 0.9)))::INT AS response_seconds,
           x.u_answer >= CASE WHEN s.shop_type = 'standard' THEN 0.13 ELSE 0.02 END AS answered,
           x.u_auto < CASE WHEN s.shop_type = 'standard' THEN 0.25 ELSE 0.70 END AS auto_reply
    FROM seed.orders AS o
    JOIN seed.shops AS s USING (shop_id)
    JOIN seed.users AS u USING (user_id)
    CROSS JOIN seed.params AS p
    CROSS JOIN (VALUES (TRUE), (FALSE)) AS b(before)
    CROSS JOIN LATERAL (SELECT RANDOM() AS u_pick, RANDOM() AS u_when, RANDOM() AS u_messages, RANDOM() AS u_answer, RANDOM() AS u_auto, RANDOM() AS u_length WHERE o.order_id > 0) AS x
    CROSS JOIN LATERAL (SELECT b.before, CASE WHEN NOT b.before THEN o.order_id END AS order_id) AS k
    WHERE x.u_pick < CASE WHEN b.before THEN 0.06 ELSE 0.07 END
  ) AS r
  WHERE r.started_at < r.seeded_at
) AS c;

-- Tickets to the platform's support. Buyers write about 3% of orders, and
-- four times as often when the order was cancelled, returned or shipped late.
-- Sellers write about payouts, listings and disputes.
INSERT INTO support_tickets (ticket_id, requester_type, user_id, shop_id, order_id, category, priority, channel, status, satisfaction_score,
                             created_at, first_response_at, resolved_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY t.created_at, t.user_id), t.requester_type, t.user_id, t.shop_id, t.order_id, t.category, t.priority, t.channel,
       CASE WHEN t.resolved_raw <= t.seeded_at - INTERVAL '7 days' THEN 'closed' WHEN t.resolved_raw <= t.seeded_at THEN 'resolved'
            WHEN t.responded_raw <= t.seeded_at AND t.u_wait < 0.4 THEN 'pending' ELSE 'open' END,
       -- Fewer than half rate the help; a slow answer costs points.
       CASE WHEN t.resolved_raw <= t.seeded_at AND t.u_survey < 0.45 THEN
         CASE WHEN t.u_score - t.slow < 0.08 THEN 1 WHEN t.u_score - t.slow < 0.16 THEN 2 WHEN t.u_score - t.slow < 0.30 THEN 3 WHEN t.u_score - t.slow < 0.60 THEN 4 ELSE 5 END END,
       t.created_at, CASE WHEN t.responded_raw <= t.seeded_at THEN t.responded_raw END, CASE WHEN t.resolved_raw <= t.seeded_at THEN t.resolved_raw END,
       LEAST(t.seeded_at, GREATEST(t.created_at, t.responded_raw, t.resolved_raw))
FROM (
  SELECT r.*, r.created_at + INTERVAL '1 hour' * r.response_hours AS responded_raw,
         r.created_at + INTERVAL '1 hour' * (r.response_hours + 0.5 + 140 * POWER(r.u_resolve, 3)) AS resolved_raw,
         CASE WHEN r.response_hours + 0.5 + 140 * POWER(r.u_resolve, 3) > 48 THEN 0.2 ELSE 0 END AS slow
  FROM (
    SELECT d.*,
           CASE WHEN d.u_priority < 0.05 THEN 'urgent' WHEN d.u_priority < 0.17 THEN 'high' WHEN d.u_priority < 0.82 THEN 'normal' ELSE 'low' END AS priority,
           CASE WHEN d.u_channel < 0.55 THEN 'chat' WHEN d.u_channel < 0.90 THEN 'email' ELSE 'phone' END AS channel,
           -- Chat and phone are answered within minutes, email within a working day.
           CASE WHEN d.u_channel BETWEEN 0.55 AND 0.90 THEN 0.5 + 20 * d.u_respond ELSE 0.02 + 0.5 * d.u_respond END AS response_hours
    FROM (
      SELECT 'buyer' AS requester_type, o.user_id, o.shop_id, o.order_id, p.seeded_at,
             COALESCE(o.cancelled_at, o.delivered_at, o.shipped_at, o.ordered_at) + INTERVAL '1 hour' * (1 + 140 * RANDOM()) AS created_at,
             CASE WHEN o.has_return THEN (ARRAY['refund', 'refund', 'seller_dispute'])[1 + FLOOR(x.u_category * 3)::INT]
                  WHEN o.status = 'cancelled' THEN (ARRAY['refund', 'payment', 'delivery'])[1 + FLOOR(x.u_category * 3)::INT]
                  ELSE (ARRAY['delivery', 'delivery', 'product', 'payment', 'other'])[1 + FLOOR(x.u_category * 5)::INT] END AS category,
             RANDOM() AS u_priority, RANDOM() AS u_channel, RANDOM() AS u_respond, RANDOM() AS u_resolve, RANDOM() AS u_wait, RANDOM() AS u_survey, RANDOM() AS u_score
      FROM seed.orders AS o CROSS JOIN seed.params AS p
      CROSS JOIN LATERAL (SELECT RANDOM() AS u_pick, RANDOM() AS u_category WHERE o.order_id > 0) AS x
      WHERE x.u_pick < CASE WHEN o.has_return OR o.status = 'cancelled' OR o.shipped_late THEN 0.12 ELSE 0.03 END
      UNION ALL
      -- A buyer with a question about the account, or a seller: a few for every hundred users and for every shop.
      SELECT CASE WHEN g.is_seller THEN 'seller' ELSE 'buyer' END, g.user_id, g.shop_id, NULL, p.seeded_at,
             g.since + (p.seeded_at - g.since) * RANDOM(),
             CASE WHEN g.is_seller THEN (ARRAY['payout', 'payout', 'product', 'seller_dispute', 'account', 'other'])[1 + FLOOR(RANDOM() * 6)::INT]
                  ELSE (ARRAY['account', 'account', 'payment', 'other'])[1 + FLOOR(RANDOM() * 4)::INT] END,
             RANDOM(), RANDOM(), RANDOM(), RANDOM(), RANDOM(), RANDOM(), RANDOM()
      FROM (
        SELECT FALSE AS is_seller, u.user_id, NULL::BIGINT AS shop_id, GREATEST(u.created_at, p.year_start) AS since, 1 AS n FROM seed.users AS u CROSS JOIN seed.params AS p WHERE u.user_id % 40 = 7
        UNION ALL
        SELECT TRUE, s.owner_user_id, s.shop_id, GREATEST(s.joined_at, p.year_start), 1 + (s.shop_id % 4)::INT FROM seed.shops AS s CROSS JOIN seed.params AS p WHERE s.shop_id % 3 <> 0
      ) AS g
      CROSS JOIN seed.params AS p
      CROSS JOIN LATERAL GENERATE_SERIES(1, g.n) AS k
    ) AS d
    WHERE d.created_at <= d.seeded_at
  ) AS r
) AS t;

-- Penalty points: for every order the seller cancelled or never shipped, for
-- a third of the orders shipped late, and for every banned listing. They
-- count in the calendar quarter they were given in.
INSERT INTO shop_penalty_points (penalty_id, shop_id, violation_type, points, order_id, product_id, quarter, issued_at)
SELECT ROW_NUMBER() OVER (ORDER BY v.issued_at, v.shop_id), v.shop_id, v.violation_type, v.points, v.order_id, v.product_id,
       TO_CHAR(v.issued_at AT TIME ZONE m.timezone, 'YYYY"-Q"Q'), v.issued_at
FROM (
  SELECT o.shop_id, 'non_fulfilment' AS violation_type, CASE WHEN o.cancel_reason = 'not_shipped' THEN 2 ELSE 1 END AS points, o.order_id, NULL::BIGINT AS product_id,
         o.cancelled_at + INTERVAL '1 hour' * (1 + 23 * seed.h(o.order_id, 33)) AS issued_at
  FROM seed.orders AS o WHERE o.cancel_reason IN ('out_of_stock', 'not_shipped')
  UNION ALL
  SELECT o.shop_id, 'late_shipment', 1, o.order_id, NULL, o.shipped_at + INTERVAL '1 hour' * (1 + 23 * seed.h(o.order_id, 33))
  FROM seed.orders AS o WHERE o.shipped_late AND seed.h(o.order_id, 34) < 0.33
  UNION ALL
  SELECT p.shop_id, CASE WHEN p.product_id % 3 = 1 THEN 'counterfeit' ELSE 'prohibited_listing' END, CASE WHEN p.product_id % 3 = 1 THEN 3 ELSE 2 END, NULL, p.product_id,
         p.ended_at + INTERVAL '1 minute' * (1 + 59 * seed.h(p.product_id, 33))
  FROM seed.products AS p WHERE p.kind = 'banned'
  UNION ALL
  -- Now and then a shop is caught spamming listings, being abusive in chat or faking orders.
  SELECT s.shop_id, (ARRAY['spam_listing', 'abusive_chat', 'fake_orders'])[1 + (s.shop_id % 3)::INT], 1 + (s.shop_id % 3)::INT, NULL, NULL,
         GREATEST(s.active_from, k.year_start) + (LEAST(k.seeded_at, s.active_to) - GREATEST(s.active_from, k.year_start)) * seed.h(s.shop_id, 35)
  FROM seed.shops AS s CROSS JOIN seed.params AS k WHERE s.status <> 'pending_review' AND seed.h(s.shop_id, 36) < 0.04
) AS v
JOIN seed.shops AS s USING (shop_id)
JOIN seed.markets AS m ON m.market_code = s.market_code
CROSS JOIN seed.params AS k
WHERE v.issued_at <= k.seeded_at;

-- ---------------------------------------------------------------- affiliates
-- About one user in a hundred is an affiliate; all signed up before the
-- seeded year. A few with a large following bring most of the orders.
CREATE UNLOGGED TABLE seed.affiliates AS
SELECT ROW_NUMBER() OVER (ORDER BY x.joined_at, u.user_id) AS affiliate_id, u.user_id, k.market_code,
       (ROW_NUMBER() OVER (PARTITION BY k.market_code ORDER BY x.followers DESC) - 1)::INT AS rank_no,
       COUNT(*) OVER (PARTITION BY k.market_code)::INT AS n_in_market, x.followers, x.joined_at
FROM seed.users AS u
JOIN seed.user_slots AS k ON k.slot = 1 + (u.user_id - 1) % 100
CROSS JOIN seed.params AS p
CROSS JOIN LATERAL (SELECT (300 * EXP(RANDOM_NORMAL(2, 1.8)))::INT AS followers, u.created_at + (p.year_start - INTERVAL '1 day' - u.created_at) * RANDOM() AS joined_at) AS x
WHERE u.created_at < p.year_start - INTERVAL '30 days' AND seed.h(u.user_id, 37) < 0.028;

INSERT INTO affiliates (affiliate_id, user_id, market_code, tier, main_channel, follower_count, status, joined_at, updated_at)
SELECT affiliate_id, user_id, market_code,
       CASE WHEN followers > 100000 THEN 'key_opinion_leader' WHEN followers > 10000 THEN 'premium' ELSE 'standard' END,
       (ARRAY['tiktok', 'tiktok', 'tiktok', 'facebook', 'facebook', 'instagram', 'instagram', 'youtube', 'blog', 'messaging'])[1 + (user_id % 10)::INT],
       followers, CASE WHEN affiliate_id % 40 = 0 THEN 'suspended' ELSE 'active' END, joined_at, joined_at
FROM seed.affiliates ORDER BY affiliate_id;

-- The lines of orders that came through an affiliate link, and the commission
-- on each: 3%, 5% or 8% by tier. It is owed once the order completes and paid
-- out a month later; a cancelled order earns nothing.
INSERT INTO affiliate_conversions (affiliate_conversion_id, affiliate_id, order_id, order_item_id, commission_rate, commission_amount, status, clicked_at, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY i.ordered_at, i.order_item_id), a.affiliate_id, i.order_id, i.order_item_id, x.rate, ROUND(x.rate * i.unit_price * i.quantity, 2),
       CASE WHEN o.status = 'cancelled' THEN 'rejected' WHEN o.status <> 'completed' THEN 'pending'
            WHEN o.completed_at < p.seeded_at - INTERVAL '30 days' THEN 'paid' ELSE 'approved' END,
       i.ordered_at - INTERVAL '1 second' * (30 + 86400 * 3 * POWER(seed.h(o.order_id, 39), 4)), i.ordered_at,
       COALESCE(o.cancelled_at, o.completed_at + CASE WHEN o.completed_at < p.seeded_at - INTERVAL '30 days' THEN INTERVAL '30 days' ELSE INTERVAL '0' END, i.ordered_at)
FROM seed.orders AS o
JOIN seed.items AS i USING (order_id)
JOIN (SELECT market_code, MAX(n_in_market) AS n_in_market FROM seed.affiliates GROUP BY market_code) AS n ON n.market_code = o.market_code
JOIN seed.affiliates AS a ON a.market_code = o.market_code AND a.rank_no = FLOOR(n.n_in_market * POWER(seed.h(o.order_id, 38), 4))::INT
CROSS JOIN seed.params AS p
CROSS JOIN LATERAL (SELECT CASE WHEN a.followers > 100000 THEN 0.08 WHEN a.followers > 10000 THEN 0.05 ELSE 0.03 END::NUMERIC(6, 4) AS rate) AS x
WHERE o.drawn_source = 'affiliate' AND o.live_session_id IS NULL;

-- ------------------------------------------------------------------ follows
-- A buyer follows about one shop in nine they have bought from, a while after
-- the first order; one follower in twelve has unfollowed since.
INSERT INTO shop_follows (follow_id, user_id, shop_id, is_active, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY f.created_at, f.user_id, f.shop_id), f.user_id, f.shop_id, f.unfollowed_at IS NULL, f.created_at, COALESCE(f.unfollowed_at, f.created_at)
FROM (
  SELECT b.user_id, b.shop_id, x.created_at,
         CASE WHEN seed.h(b.user_id, b.shop_id::INT + 1) < 0.085 THEN x.created_at + (p.seeded_at - x.created_at) * seed.h(b.user_id, b.shop_id::INT + 2) END AS unfollowed_at
  FROM (SELECT user_id, shop_id, MIN(ordered_at) AS first_at FROM seed.orders GROUP BY user_id, shop_id) AS b
  CROSS JOIN seed.params AS p
  CROSS JOIN LATERAL (SELECT b.first_at + INTERVAL '1 second' * (60 + 600000 * POWER(seed.h(b.user_id, b.shop_id::INT), 3)) AS created_at) AS x
  WHERE seed.h(b.shop_id, (b.user_id % 1000000)::INT) < 0.11 AND x.created_at <= p.seeded_at
) AS f;
