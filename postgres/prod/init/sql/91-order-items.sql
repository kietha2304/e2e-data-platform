-- order_items, order_vouchers
-- Indexes, foreign key checks and statistics for the tables this session owns.

-- A foreign key is checked with a join, which gets this much memory.
SET maintenance_work_mem = '192MB';

CREATE INDEX order_items_order_id_idx ON order_items (order_id);
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_order_id_fkey;
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_product_id_fkey;
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_variant_id_fkey;
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_campaign_id_fkey;
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_ad_click_id_fkey;
ALTER TABLE order_items VALIDATE CONSTRAINT order_items_live_session_id_fkey;
ANALYZE order_items;

CREATE INDEX order_vouchers_order_id_idx ON order_vouchers (order_id);
ALTER TABLE order_vouchers VALIDATE CONSTRAINT order_vouchers_order_id_fkey;
ALTER TABLE order_vouchers VALIDATE CONSTRAINT order_vouchers_voucher_id_fkey;
ANALYZE order_vouchers;
