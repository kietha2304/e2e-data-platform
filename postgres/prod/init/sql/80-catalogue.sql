-- reference tables, the catalogue and promotions
-- Indexes of tables that are complete before the last tables are loaded: they are
-- built beside those loaders. 91-catalogue.sql checks the foreign keys afterwards.

CREATE UNIQUE INDEX brands_name_key ON brands (name);

CREATE UNIQUE INDEX fulfilment_centres_code_key ON fulfilment_centres (code);

CREATE INDEX products_shop_id_idx ON products (shop_id);
CREATE INDEX products_updated_at_idx ON products (updated_at);

CREATE UNIQUE INDEX product_variants_sku_key ON product_variants (sku);
CREATE INDEX product_variants_product_id_idx ON product_variants (product_id);
CREATE INDEX product_variants_updated_at_idx ON product_variants (updated_at);

CREATE INDEX product_price_history_variant_id_idx ON product_price_history (variant_id);
CREATE INDEX product_price_history_changed_at_idx ON product_price_history (changed_at);

CREATE INDEX product_status_history_product_id_idx ON product_status_history (product_id);
CREATE INDEX product_status_history_changed_at_idx ON product_status_history (changed_at);

CREATE INDEX campaign_products_campaign_id_idx ON campaign_products (campaign_id);
CREATE INDEX campaign_products_updated_at_idx ON campaign_products (updated_at);

CREATE INDEX shop_promotions_shop_id_idx ON shop_promotions (shop_id);
CREATE INDEX shop_promotions_updated_at_idx ON shop_promotions (updated_at);

CREATE INDEX shop_promotion_items_shop_promotion_id_idx ON shop_promotion_items (shop_promotion_id);
