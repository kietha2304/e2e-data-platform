-- order_settlements, shop_wallet_transactions, shop_withdrawals, coin_transactions, vouchers, voucher_claims
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE UNIQUE INDEX order_settlements_order_id_key ON order_settlements (order_id);
CREATE INDEX order_settlements_shop_id_idx ON order_settlements (shop_id);
ALTER TABLE order_settlements VALIDATE CONSTRAINT order_settlements_order_id_fkey;
ALTER TABLE order_settlements VALIDATE CONSTRAINT order_settlements_shop_id_fkey;
ANALYZE order_settlements;

CREATE INDEX shop_wallet_transactions_shop_id_idx ON shop_wallet_transactions (shop_id);
CREATE INDEX shop_wallet_transactions_created_at_idx ON shop_wallet_transactions (created_at);
ALTER TABLE shop_wallet_transactions VALIDATE CONSTRAINT shop_wallet_transactions_shop_id_fkey;
ALTER TABLE shop_wallet_transactions VALIDATE CONSTRAINT shop_wallet_transactions_order_id_fkey;
ALTER TABLE shop_wallet_transactions VALIDATE CONSTRAINT shop_wallet_transactions_withdrawal_id_fkey;
ANALYZE shop_wallet_transactions;

CREATE INDEX shop_withdrawals_shop_id_idx ON shop_withdrawals (shop_id);
CREATE INDEX shop_withdrawals_updated_at_idx ON shop_withdrawals (updated_at);
ALTER TABLE shop_withdrawals VALIDATE CONSTRAINT shop_withdrawals_shop_id_fkey;
ANALYZE shop_withdrawals;

CREATE INDEX coin_transactions_user_id_idx ON coin_transactions (user_id);
CREATE INDEX coin_transactions_created_at_idx ON coin_transactions (created_at);
ALTER TABLE coin_transactions VALIDATE CONSTRAINT coin_transactions_user_id_fkey;
ALTER TABLE coin_transactions VALIDATE CONSTRAINT coin_transactions_order_id_fkey;
ANALYZE coin_transactions;

CREATE UNIQUE INDEX vouchers_code_key ON vouchers (code);
CREATE INDEX vouchers_updated_at_idx ON vouchers (updated_at);
ALTER TABLE vouchers VALIDATE CONSTRAINT vouchers_market_code_fkey;
ALTER TABLE vouchers VALIDATE CONSTRAINT vouchers_shop_id_fkey;
ANALYZE vouchers;

CREATE INDEX voucher_claims_user_id_idx ON voucher_claims (user_id);
CREATE INDEX voucher_claims_updated_at_idx ON voucher_claims (updated_at);
ALTER TABLE voucher_claims VALIDATE CONSTRAINT voucher_claims_voucher_id_fkey;
ALTER TABLE voucher_claims VALIDATE CONSTRAINT voucher_claims_user_id_fkey;
ANALYZE voucher_claims;
