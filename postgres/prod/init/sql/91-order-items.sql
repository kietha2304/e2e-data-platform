-- order_items
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE INDEX order_items_order_id_idx ON order_items (order_id);
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_order_id_fkey;
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_product_id_fkey;
ANALYZE order_items;
