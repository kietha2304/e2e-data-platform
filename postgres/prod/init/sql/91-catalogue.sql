-- reference tables, the catalogue and promotions
-- Indexes, foreign key checks and statistics for the tables this session owns.

ANALYZE brands;

ALTER TABLE fulfilment_centres VALIDATE CONSTRAINT fulfilment_centres_market_code_fkey;
ANALYZE fulfilment_centres;

ALTER TABLE categories VALIDATE CONSTRAINT categories_parent_category_id_fkey;
ANALYZE categories;

ALTER TABLE logistics_channels VALIDATE CONSTRAINT logistics_channels_market_code_fkey;
ANALYZE logistics_channels;

ALTER TABLE payment_methods VALIDATE CONSTRAINT payment_methods_market_code_fkey;
ANALYZE payment_methods;

ALTER TABLE commission_rates VALIDATE CONSTRAINT commission_rates_market_code_fkey;
ALTER TABLE commission_rates VALIDATE CONSTRAINT commission_rates_category_id_fkey;
ANALYZE commission_rates;

ALTER TABLE platform_campaigns VALIDATE CONSTRAINT platform_campaigns_market_code_fkey;
ANALYZE platform_campaigns;

ALTER TABLE products VALIDATE CONSTRAINT products_shop_id_fkey;
ALTER TABLE products VALIDATE CONSTRAINT products_category_id_fkey;
ALTER TABLE products VALIDATE CONSTRAINT products_brand_id_fkey;
ANALYZE products;

ALTER TABLE product_variants VALIDATE CONSTRAINT product_variants_product_id_fkey;
ANALYZE product_variants;

ALTER TABLE product_price_history VALIDATE CONSTRAINT product_price_history_variant_id_fkey;
ANALYZE product_price_history;

ALTER TABLE product_status_history VALIDATE CONSTRAINT product_status_history_product_id_fkey;
ANALYZE product_status_history;

ALTER TABLE campaign_products VALIDATE CONSTRAINT campaign_products_campaign_id_fkey;
ALTER TABLE campaign_products VALIDATE CONSTRAINT campaign_products_variant_id_fkey;
ANALYZE campaign_products;

ALTER TABLE shop_promotions VALIDATE CONSTRAINT shop_promotions_shop_id_fkey;
ANALYZE shop_promotions;

ALTER TABLE shop_promotion_items VALIDATE CONSTRAINT shop_promotion_items_shop_promotion_id_fkey;
ALTER TABLE shop_promotion_items VALIDATE CONSTRAINT shop_promotion_items_variant_id_fkey;
ANALYZE shop_promotion_items;

ANALYZE markets, exchange_rates;
