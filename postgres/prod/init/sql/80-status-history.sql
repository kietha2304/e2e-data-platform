-- order_status_history
-- Indexes of tables that are complete before the last tables are loaded: they are
-- built beside those loaders. 91-status-history.sql checks the foreign keys afterwards.

CREATE INDEX order_status_history_order_id_idx ON order_status_history (order_id);
