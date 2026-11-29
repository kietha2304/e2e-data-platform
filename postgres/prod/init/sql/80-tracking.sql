-- shipment_tracking_events
-- Indexes of tables that are complete before the last tables are loaded: they are
-- built beside those loaders. 91-tracking.sql checks the foreign keys afterwards.

CREATE INDEX shipment_tracking_events_shipment_id_idx ON shipment_tracking_events (shipment_id);
