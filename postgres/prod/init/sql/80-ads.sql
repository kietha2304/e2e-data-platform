-- the advertising tables, product_daily_traffic, search_keyword_daily
-- Indexes of tables that are complete before the last tables are loaded: they are
-- built beside those loaders. 91-ads.sql checks the foreign keys afterwards.

CREATE INDEX ad_campaigns_shop_id_idx ON ad_campaigns (shop_id);
CREATE INDEX ad_campaigns_updated_at_idx ON ad_campaigns (updated_at);

CREATE INDEX ads_ad_campaign_id_idx ON ads (ad_campaign_id);
CREATE INDEX ads_updated_at_idx ON ads (updated_at);

CREATE INDEX ad_keywords_ad_id_idx ON ad_keywords (ad_id);
CREATE INDEX ad_keywords_updated_at_idx ON ad_keywords (updated_at);

CREATE INDEX ad_clicks_clicked_at_idx ON ad_clicks (clicked_at);

CREATE INDEX ad_daily_stats_updated_at_idx ON ad_daily_stats (updated_at);

CREATE INDEX ad_credit_transactions_shop_id_idx ON ad_credit_transactions (shop_id);
CREATE INDEX ad_credit_transactions_created_at_idx ON ad_credit_transactions (created_at);

CREATE INDEX product_daily_traffic_updated_at_idx ON product_daily_traffic (updated_at);

CREATE INDEX search_keyword_daily_updated_at_idx ON search_keyword_daily (updated_at);
