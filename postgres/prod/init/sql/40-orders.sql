-- checkouts and orders.

-- Rows are written in the order of their ids throughout the seed: appending to
-- the primary key's index is far cheaper than inserting all over it. Here that
-- means sorting a million wide rows, which gets the memory to do it.
SET work_mem = '192MB';

INSERT INTO checkouts (checkout_id, user_id, cart_id, market_code, platform, payment_method_id, currency_code, order_count, total_amount, created_at, updated_at)
SELECT c.checkout_id, c.user_id, k.cart_id, c.market_code, c.platform, c.payment_method_id, m.currency_code, t.order_count, t.total_amount, c.ordered_at,
       -- A prepaid checkout last changed when it was paid.
       CASE WHEN NOT c.is_cod AND NOT c.never_paid AND c.paid_raw <= p.seeded_at THEN c.paid_raw ELSE c.ordered_at END
FROM seed.checkouts AS c
JOIN seed.markets AS m USING (market_code)
JOIN seed.checkout_totals AS t USING (checkout_id)
LEFT JOIN seed.carts AS k USING (checkout_id)
CROSS JOIN seed.params AS p
ORDER BY c.checkout_id;

-- What led to the order: the live stream or the affiliate link it came from,
-- else an ad one of its lines is credited to, else the campaign whose prices
-- it was bought at, else search or browsing.
INSERT INTO orders (order_id, order_sn, checkout_id, user_id, shop_id, market_code, shipping_address_id, logistics_channel_id, status, cancel_reason,
                    cancelled_by, is_cod, source, currency_code, items_amount, shop_voucher_amount, platform_voucher_amount, coins_redeemed_amount,
                    shipping_fee, shipping_discount_amount, total_amount, ship_by_at, ordered_at, paid_at, shipped_at, delivered_at, completed_at,
                    cancelled_at, created_at, updated_at)
SELECT o.order_id, TO_CHAR(o.ordered_at, 'YYMMDD') || o.market_code || LPAD(o.order_id::TEXT, 8, '0'), o.checkout_id, o.user_id, o.shop_id, o.market_code,
       o.shipping_address_id, o.logistics_channel_id, o.status, o.cancel_reason, o.cancelled_by, o.is_cod,
       CASE WHEN o.live_session_id IS NOT NULL THEN 'live' WHEN o.drawn_source = 'affiliate' THEN 'affiliate' WHEN a.order_id IS NOT NULL THEN 'ads'
            WHEN o.order_in_campaign THEN 'campaign' ELSE o.drawn_source END,
       m.currency_code, y.items_amount, y.shop_voucher_amount, y.platform_voucher_amount, y.coins_redeemed_amount, y.shipping_fee, y.shipping_discount_amount,
       y.total_amount, o.ship_by_at, o.ordered_at, o.paid_at, o.shipped_at, o.delivered_at, o.completed_at, o.cancelled_at, o.ordered_at,
       GREATEST(o.ordered_at, o.paid_at, o.shipped_at, o.delivered_at, o.completed_at, o.cancelled_at)
FROM seed.orders AS o
JOIN seed.markets AS m USING (market_code)
JOIN seed.order_money AS y USING (order_id)
LEFT JOIN (SELECT DISTINCT order_id FROM seed.item_ads) AS a USING (order_id)
ORDER BY o.order_id;
