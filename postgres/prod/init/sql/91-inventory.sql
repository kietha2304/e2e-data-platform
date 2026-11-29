-- inventory_movements, inventory_levels
-- Indexes, foreign key checks and statistics for the tables this session owns.

-- A foreign key is checked with a join, which gets this much memory.
SET maintenance_work_mem = '192MB';

ALTER TABLE inventory_movements VALIDATE CONSTRAINT inventory_movements_variant_id_fkey;
ALTER TABLE inventory_movements VALIDATE CONSTRAINT inventory_movements_fulfilment_centre_id_fkey;
ALTER TABLE inventory_movements VALIDATE CONSTRAINT inventory_movements_order_item_id_fkey;
ANALYZE inventory_movements;

ALTER TABLE inventory_levels VALIDATE CONSTRAINT inventory_levels_variant_id_fkey;
ALTER TABLE inventory_levels VALIDATE CONSTRAINT inventory_levels_fulfilment_centre_id_fkey;
ANALYZE inventory_levels;
