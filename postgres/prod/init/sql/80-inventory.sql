-- inventory_movements, inventory_levels
-- Indexes of tables that are complete before the last tables are loaded: they are
-- built beside those loaders. 91-inventory.sql checks the foreign keys afterwards.

-- Batch ingestion reads the ledgers by the time a row was written.
CREATE INDEX inventory_movements_created_at_idx ON inventory_movements (created_at);

-- One row per variant and place; the seller's own stock is the place without a fulfilment centre.
CREATE UNIQUE INDEX inventory_levels_place_key ON inventory_levels (variant_id, fulfilment_centre_id) NULLS NOT DISTINCT;
