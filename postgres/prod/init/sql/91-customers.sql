-- customers, customer_addresses, product_reviews, support_tickets
-- Indexes, foreign key checks and statistics for the tables this session owns.

-- The updated_at indexes serve batch ingestion, which reads the rows changed since its last run.
CREATE UNIQUE INDEX customers_email_key ON customers (email);
CREATE INDEX customers_updated_at_idx ON customers (updated_at);
ALTER TABLE customers VALIDATE CONSTRAINT customers_country_code_fkey;
ANALYZE customers;

CREATE INDEX customer_addresses_customer_id_idx ON customer_addresses (customer_id);
CREATE INDEX customer_addresses_updated_at_idx ON customer_addresses (updated_at);
ALTER TABLE customer_addresses VALIDATE CONSTRAINT customer_addresses_customer_id_fkey;
ALTER TABLE customer_addresses VALIDATE CONSTRAINT customer_addresses_country_code_fkey;
ANALYZE customer_addresses;

CREATE INDEX product_reviews_updated_at_idx ON product_reviews (updated_at);
CREATE INDEX product_reviews_order_item_id_idx ON product_reviews (order_item_id);
ALTER TABLE product_reviews VALIDATE CONSTRAINT product_reviews_product_id_fkey;
ALTER TABLE product_reviews VALIDATE CONSTRAINT product_reviews_customer_id_fkey;
ALTER TABLE product_reviews VALIDATE CONSTRAINT product_reviews_order_item_id_fkey;
ANALYZE product_reviews;

CREATE INDEX support_tickets_updated_at_idx ON support_tickets (updated_at);
CREATE INDEX support_tickets_order_id_idx ON support_tickets (order_id);
CREATE INDEX support_tickets_open_idx ON support_tickets (status, ticket_id) WHERE status IN ('open', 'pending');
ALTER TABLE support_tickets VALIDATE CONSTRAINT support_tickets_customer_id_fkey;
ALTER TABLE support_tickets VALIDATE CONSTRAINT support_tickets_order_id_fkey;
ANALYZE support_tickets;
