-- orders
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE INDEX orders_customer_id_idx ON orders (customer_id);
-- The application looks for orders that are still moving; most are not.
CREATE INDEX orders_open_idx ON orders (status, order_id) WHERE status IN ('pending', 'paid', 'shipped');
ALTER TABLE orders VALIDATE CONSTRAINT orders_customer_id_fkey;
ALTER TABLE orders VALIDATE CONSTRAINT orders_shipping_address_id_fkey;
ALTER TABLE orders VALIDATE CONSTRAINT orders_promotion_id_fkey;
ANALYZE orders;
