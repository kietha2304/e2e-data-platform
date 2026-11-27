-- payments, refunds, returns, return_items
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE INDEX payments_order_id_idx ON payments (order_id);
ALTER TABLE payments VALIDATE CONSTRAINT payments_order_id_fkey;
ANALYZE payments;

CREATE INDEX returns_order_id_idx ON returns (order_id);
CREATE INDEX returns_open_idx ON returns (status, return_id) WHERE status IN ('requested', 'approved', 'received');
ALTER TABLE returns VALIDATE CONSTRAINT returns_order_id_fkey;
ANALYZE returns;

CREATE INDEX return_items_return_id_idx ON return_items (return_id);
CREATE INDEX return_items_order_item_id_idx ON return_items (order_item_id);
ALTER TABLE return_items VALIDATE CONSTRAINT return_items_return_id_fkey;
ALTER TABLE return_items VALIDATE CONSTRAINT return_items_order_item_id_fkey;
ANALYZE return_items;

CREATE INDEX refunds_order_id_idx ON refunds (order_id);
CREATE INDEX refunds_payment_id_idx ON refunds (payment_id);
CREATE INDEX refunds_return_id_idx ON refunds (return_id);
CREATE INDEX refunds_pending_idx ON refunds (refund_id) WHERE status = 'pending';
ALTER TABLE refunds VALIDATE CONSTRAINT refunds_payment_id_fkey;
ALTER TABLE refunds VALIDATE CONSTRAINT refunds_order_id_fkey;
ALTER TABLE refunds VALIDATE CONSTRAINT refunds_return_id_fkey;
ANALYZE refunds;
