-- shipments, payments, refunds, returns, return_items
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE UNIQUE INDEX shipments_order_id_key ON shipments (order_id);
CREATE UNIQUE INDEX shipments_tracking_number_key ON shipments (tracking_number);
CREATE INDEX shipments_open_idx ON shipments (status, shipment_id) WHERE status NOT IN ('delivered', 'returned_to_sender', 'lost');
ALTER TABLE shipments VALIDATE CONSTRAINT shipments_order_id_fkey;
ALTER TABLE shipments VALIDATE CONSTRAINT shipments_logistics_channel_id_fkey;
ALTER TABLE shipments VALIDATE CONSTRAINT shipments_fulfilment_centre_id_fkey;
ANALYZE shipments;

CREATE INDEX payments_checkout_id_idx ON payments (checkout_id);
CREATE INDEX payments_order_id_idx ON payments (order_id) WHERE order_id IS NOT NULL;
ALTER TABLE payments VALIDATE CONSTRAINT payments_checkout_id_fkey;
ALTER TABLE payments VALIDATE CONSTRAINT payments_order_id_fkey;
ALTER TABLE payments VALIDATE CONSTRAINT payments_payment_method_id_fkey;
ANALYZE payments;

CREATE INDEX refunds_order_id_idx ON refunds (order_id);
ALTER TABLE refunds VALIDATE CONSTRAINT refunds_order_id_fkey;
ALTER TABLE refunds VALIDATE CONSTRAINT refunds_payment_id_fkey;
ALTER TABLE refunds VALIDATE CONSTRAINT refunds_return_id_fkey;
ANALYZE refunds;

CREATE INDEX returns_order_id_idx ON returns (order_id);
CREATE INDEX returns_open_idx ON returns (status, return_id) WHERE status IN ('requested', 'accepted', 'disputed');
ALTER TABLE returns VALIDATE CONSTRAINT returns_order_id_fkey;
ALTER TABLE returns VALIDATE CONSTRAINT returns_user_id_fkey;
ANALYZE returns;

CREATE INDEX return_items_return_id_idx ON return_items (return_id);
ALTER TABLE return_items VALIDATE CONSTRAINT return_items_return_id_fkey;
ALTER TABLE return_items VALIDATE CONSTRAINT return_items_order_item_id_fkey;
ANALYZE return_items;
