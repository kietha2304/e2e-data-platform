-- the advertising tables, product_daily_traffic, search_keyword_daily
-- Indexes, foreign key checks and statistics for the tables this session owns.

ALTER TABLE ad_campaigns VALIDATE CONSTRAINT ad_campaigns_shop_id_fkey;
ANALYZE ad_campaigns;

ALTER TABLE ads VALIDATE CONSTRAINT ads_ad_campaign_id_fkey;
ALTER TABLE ads VALIDATE CONSTRAINT ads_product_id_fkey;
ANALYZE ads;

ALTER TABLE ad_keywords VALIDATE CONSTRAINT ad_keywords_ad_id_fkey;
ANALYZE ad_keywords;

ALTER TABLE ad_clicks VALIDATE CONSTRAINT ad_clicks_ad_id_fkey;
ALTER TABLE ad_clicks VALIDATE CONSTRAINT ad_clicks_ad_keyword_id_fkey;
ALTER TABLE ad_clicks VALIDATE CONSTRAINT ad_clicks_user_id_fkey;
ANALYZE ad_clicks;

ALTER TABLE ad_daily_stats VALIDATE CONSTRAINT ad_daily_stats_ad_id_fkey;
ANALYZE ad_daily_stats;

ALTER TABLE ad_credit_transactions VALIDATE CONSTRAINT ad_credit_transactions_shop_id_fkey;
ANALYZE ad_credit_transactions;

ALTER TABLE product_daily_traffic VALIDATE CONSTRAINT product_daily_traffic_product_id_fkey;
ANALYZE product_daily_traffic;

ALTER TABLE search_keyword_daily VALIDATE CONSTRAINT search_keyword_daily_market_code_fkey;
ANALYZE search_keyword_daily;
