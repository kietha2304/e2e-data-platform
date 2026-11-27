-- inventory_movements, inventory_levels, purchase_orders, purchase_order_items
-- Indexes, foreign key checks and statistics for the tables this session owns.

-- Batch ingestion reads inventory_movements by created_at.
CREATE INDEX inventory_movements_created_at_idx ON inventory_movements (created_at);
-- Needed when an order line is deleted, to clear the reference to it.
CREATE INDEX inventory_movements_order_item_id_idx ON inventory_movements (order_item_id) WHERE order_item_id IS NOT NULL;
ALTER TABLE inventory_movements VALIDATE CONSTRAINT inventory_movements_product_id_fkey;
ALTER TABLE inventory_movements VALIDATE CONSTRAINT inventory_movements_warehouse_id_fkey;
ALTER TABLE inventory_movements VALIDATE CONSTRAINT inventory_movements_order_item_id_fkey;
ALTER TABLE inventory_movements VALIDATE CONSTRAINT inventory_movements_purchase_order_item_id_fkey;
ANALYZE inventory_movements;

ALTER TABLE inventory_levels VALIDATE CONSTRAINT inventory_levels_product_id_fkey;
ALTER TABLE inventory_levels VALIDATE CONSTRAINT inventory_levels_warehouse_id_fkey;
ANALYZE inventory_levels;

CREATE INDEX purchase_orders_updated_at_idx ON purchase_orders (updated_at);
CREATE INDEX purchase_orders_open_idx ON purchase_orders (expected_at) WHERE status = 'sent';
ALTER TABLE purchase_orders VALIDATE CONSTRAINT purchase_orders_supplier_id_fkey;
ALTER TABLE purchase_orders VALIDATE CONSTRAINT purchase_orders_warehouse_id_fkey;
ANALYZE purchase_orders;

CREATE INDEX purchase_order_items_purchase_order_id_idx ON purchase_order_items (purchase_order_id);
CREATE INDEX purchase_order_items_updated_at_idx ON purchase_order_items (updated_at);
ALTER TABLE purchase_order_items VALIDATE CONSTRAINT purchase_order_items_purchase_order_id_fkey;
ALTER TABLE purchase_order_items VALIDATE CONSTRAINT purchase_order_items_product_id_fkey;
ANALYZE purchase_order_items;
