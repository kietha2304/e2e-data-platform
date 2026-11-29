-- shipment_tracking_events
-- Indexes, foreign key checks and statistics for the tables this session owns.

-- A foreign key is checked with a join, which gets this much memory.
SET maintenance_work_mem = '192MB';

ALTER TABLE shipment_tracking_events VALIDATE CONSTRAINT shipment_tracking_events_shipment_id_fkey;
ANALYZE shipment_tracking_events;
