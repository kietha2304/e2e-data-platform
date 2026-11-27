-- shipments
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE INDEX shipments_order_id_idx ON shipments (order_id);
CREATE INDEX shipments_open_idx ON shipments (status, shipment_id) WHERE status IN ('preparing', 'in_transit');
ALTER TABLE shipments VALIDATE CONSTRAINT shipments_order_id_fkey;
ALTER TABLE shipments VALIDATE CONSTRAINT shipments_warehouse_id_fkey;
ALTER TABLE shipments VALIDATE CONSTRAINT shipments_carrier_id_fkey;
ANALYZE shipments;
