-- order_status_history
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE INDEX order_status_history_order_id_idx ON order_status_history (order_id);
ALTER TABLE order_status_history VALIDATE CONSTRAINT order_status_history_order_id_fkey;
ANALYZE order_status_history;
