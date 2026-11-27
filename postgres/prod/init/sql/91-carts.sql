-- carts, cart_items
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE INDEX carts_order_id_idx ON carts (order_id);
CREATE INDEX carts_open_idx ON carts (created_at) WHERE status = 'open';
ALTER TABLE carts VALIDATE CONSTRAINT carts_customer_id_fkey;
ALTER TABLE carts VALIDATE CONSTRAINT carts_order_id_fkey;
ANALYZE carts;

CREATE INDEX cart_items_cart_id_idx ON cart_items (cart_id);
ALTER TABLE cart_items VALIDATE CONSTRAINT cart_items_cart_id_fkey;
ALTER TABLE cart_items VALIDATE CONSTRAINT cart_items_product_id_fkey;
ANALYZE cart_items;
