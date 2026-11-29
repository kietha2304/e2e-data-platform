-- order_status_history
-- Indexes, foreign key checks and statistics for the tables this session owns.

-- A foreign key is checked with a join, which gets this much memory.
SET maintenance_work_mem = '192MB';

ALTER TABLE order_status_history VALIDATE CONSTRAINT order_status_history_order_id_fkey;
ANALYZE order_status_history;
