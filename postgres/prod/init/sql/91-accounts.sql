-- users, shops and what hangs off them, carts, reviews, chats, tickets, affiliates
-- Indexes, foreign key checks and statistics for the tables this session owns.

-- The updated_at indexes serve batch ingestion, which reads the rows changed since its last run.
CREATE UNIQUE INDEX users_username_key ON users (username);
CREATE UNIQUE INDEX users_email_key ON users (email);
CREATE INDEX users_updated_at_idx ON users (updated_at);
ALTER TABLE users VALIDATE CONSTRAINT users_market_code_fkey;
ANALYZE users;

CREATE INDEX user_addresses_user_id_idx ON user_addresses (user_id);
CREATE INDEX user_addresses_updated_at_idx ON user_addresses (updated_at);
ALTER TABLE user_addresses VALIDATE CONSTRAINT user_addresses_user_id_fkey;
ALTER TABLE user_addresses VALIDATE CONSTRAINT user_addresses_market_code_fkey;
ANALYZE user_addresses;

CREATE INDEX shops_owner_user_id_idx ON shops (owner_user_id);
CREATE INDEX shops_updated_at_idx ON shops (updated_at);
ALTER TABLE shops VALIDATE CONSTRAINT shops_owner_user_id_fkey;
ALTER TABLE shops VALIDATE CONSTRAINT shops_market_code_fkey;
ANALYZE shops;

CREATE INDEX shop_staff_shop_id_idx ON shop_staff (shop_id);
CREATE INDEX shop_staff_updated_at_idx ON shop_staff (updated_at);
ALTER TABLE shop_staff VALIDATE CONSTRAINT shop_staff_shop_id_fkey;
ALTER TABLE shop_staff VALIDATE CONSTRAINT shop_staff_user_id_fkey;
ANALYZE shop_staff;

CREATE INDEX shop_status_history_shop_id_idx ON shop_status_history (shop_id);
CREATE INDEX shop_status_history_changed_at_idx ON shop_status_history (changed_at);
ALTER TABLE shop_status_history VALIDATE CONSTRAINT shop_status_history_shop_id_fkey;
ANALYZE shop_status_history;

CREATE INDEX shop_follows_shop_id_idx ON shop_follows (shop_id);
CREATE INDEX shop_follows_updated_at_idx ON shop_follows (updated_at);
ALTER TABLE shop_follows VALIDATE CONSTRAINT shop_follows_user_id_fkey;
ALTER TABLE shop_follows VALIDATE CONSTRAINT shop_follows_shop_id_fkey;
ANALYZE shop_follows;

CREATE INDEX carts_user_id_idx ON carts (user_id);
CREATE INDEX carts_active_idx ON carts (updated_at) WHERE status = 'active';
ALTER TABLE carts VALIDATE CONSTRAINT carts_user_id_fkey;
ANALYZE carts;

CREATE INDEX cart_items_cart_id_idx ON cart_items (cart_id);
ALTER TABLE cart_items VALIDATE CONSTRAINT cart_items_cart_id_fkey;
ALTER TABLE cart_items VALIDATE CONSTRAINT cart_items_variant_id_fkey;
ANALYZE cart_items;

CREATE UNIQUE INDEX product_reviews_order_item_id_key ON product_reviews (order_item_id);
CREATE INDEX product_reviews_shop_id_idx ON product_reviews (shop_id);
CREATE INDEX product_reviews_updated_at_idx ON product_reviews (updated_at);
ALTER TABLE product_reviews VALIDATE CONSTRAINT product_reviews_order_item_id_fkey;
ALTER TABLE product_reviews VALIDATE CONSTRAINT product_reviews_product_id_fkey;
ALTER TABLE product_reviews VALIDATE CONSTRAINT product_reviews_shop_id_fkey;
ALTER TABLE product_reviews VALIDATE CONSTRAINT product_reviews_user_id_fkey;
ANALYZE product_reviews;

CREATE INDEX chat_conversations_shop_id_idx ON chat_conversations (shop_id);
CREATE INDEX chat_conversations_updated_at_idx ON chat_conversations (updated_at);
ALTER TABLE chat_conversations VALIDATE CONSTRAINT chat_conversations_user_id_fkey;
ALTER TABLE chat_conversations VALIDATE CONSTRAINT chat_conversations_shop_id_fkey;
ALTER TABLE chat_conversations VALIDATE CONSTRAINT chat_conversations_order_id_fkey;
ANALYZE chat_conversations;

CREATE INDEX support_tickets_updated_at_idx ON support_tickets (updated_at);
CREATE INDEX support_tickets_open_idx ON support_tickets (status, ticket_id) WHERE status IN ('open', 'pending');
ALTER TABLE support_tickets VALIDATE CONSTRAINT support_tickets_user_id_fkey;
ALTER TABLE support_tickets VALIDATE CONSTRAINT support_tickets_shop_id_fkey;
ALTER TABLE support_tickets VALIDATE CONSTRAINT support_tickets_order_id_fkey;
ANALYZE support_tickets;

CREATE INDEX shop_penalty_points_shop_id_idx ON shop_penalty_points (shop_id);
CREATE INDEX shop_penalty_points_issued_at_idx ON shop_penalty_points (issued_at);
ALTER TABLE shop_penalty_points VALIDATE CONSTRAINT shop_penalty_points_shop_id_fkey;
ALTER TABLE shop_penalty_points VALIDATE CONSTRAINT shop_penalty_points_order_id_fkey;
ALTER TABLE shop_penalty_points VALIDATE CONSTRAINT shop_penalty_points_product_id_fkey;
ANALYZE shop_penalty_points;

CREATE INDEX affiliates_updated_at_idx ON affiliates (updated_at);
ALTER TABLE affiliates VALIDATE CONSTRAINT affiliates_user_id_fkey;
ALTER TABLE affiliates VALIDATE CONSTRAINT affiliates_market_code_fkey;
ANALYZE affiliates;

CREATE INDEX affiliate_conversions_order_id_idx ON affiliate_conversions (order_id);
CREATE INDEX affiliate_conversions_updated_at_idx ON affiliate_conversions (updated_at);
ALTER TABLE affiliate_conversions VALIDATE CONSTRAINT affiliate_conversions_affiliate_id_fkey;
ALTER TABLE affiliate_conversions VALIDATE CONSTRAINT affiliate_conversions_order_id_fkey;
ALTER TABLE affiliate_conversions VALIDATE CONSTRAINT affiliate_conversions_order_item_id_fkey;
ANALYZE affiliate_conversions;

CREATE INDEX live_sessions_shop_id_idx ON live_sessions (shop_id);
CREATE INDEX live_sessions_updated_at_idx ON live_sessions (updated_at);
ALTER TABLE live_sessions VALIDATE CONSTRAINT live_sessions_shop_id_fkey;
ANALYZE live_sessions;
