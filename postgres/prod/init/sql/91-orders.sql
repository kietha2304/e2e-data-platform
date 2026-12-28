-- orders, checkouts
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE UNIQUE INDEX orders_order_sn_key ON orders (order_sn);
CREATE INDEX orders_checkout_id_idx ON orders (checkout_id);
CREATE INDEX orders_user_id_idx ON orders (user_id);
CREATE INDEX orders_shop_id_idx ON orders (shop_id);
-- The application looks for orders that are still moving; most are not.
CREATE INDEX orders_open_idx ON orders (status, order_id) WHERE status IN ('unpaid', 'to_ship', 'shipped', 'delivered');
ALTER TABLE orders VALIDATE CONSTRAINT orders_checkout_id_fkey;
ALTER TABLE orders VALIDATE CONSTRAINT orders_user_id_fkey;
ALTER TABLE orders VALIDATE CONSTRAINT orders_shop_id_fkey;
ALTER TABLE orders VALIDATE CONSTRAINT orders_market_code_fkey;
ALTER TABLE orders VALIDATE CONSTRAINT orders_shipping_address_id_fkey;
ALTER TABLE orders VALIDATE CONSTRAINT orders_logistics_channel_id_fkey;
ANALYZE orders;

CREATE INDEX checkouts_user_id_idx ON checkouts (user_id);
-- Deleting an old cart looks up its checkout (ON DELETE SET NULL).
CREATE INDEX checkouts_cart_id_idx ON checkouts (cart_id) WHERE cart_id IS NOT NULL;
ALTER TABLE checkouts VALIDATE CONSTRAINT checkouts_user_id_fkey;
ALTER TABLE checkouts VALIDATE CONSTRAINT checkouts_cart_id_fkey;
ALTER TABLE checkouts VALIDATE CONSTRAINT checkouts_market_code_fkey;
ALTER TABLE checkouts VALIDATE CONSTRAINT checkouts_payment_method_id_fkey;
ANALYZE checkouts;
