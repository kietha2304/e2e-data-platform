-- reference and catalogue tables
-- Indexes, foreign key checks and statistics for the tables this session owns.

CREATE UNIQUE INDEX products_sku_key ON products (sku);
CREATE INDEX products_updated_at_idx ON products (updated_at);
ALTER TABLE products VALIDATE CONSTRAINT products_category_id_fkey;
ALTER TABLE products VALIDATE CONSTRAINT products_brand_id_fkey;
ALTER TABLE products VALIDATE CONSTRAINT products_supplier_id_fkey;

CREATE INDEX product_price_history_changed_at_idx ON product_price_history (changed_at);
ALTER TABLE product_price_history VALIDATE CONSTRAINT product_price_history_product_id_fkey;

CREATE INDEX suppliers_updated_at_idx ON suppliers (updated_at);
CREATE INDEX promotions_updated_at_idx ON promotions (updated_at);
ALTER TABLE categories VALIDATE CONSTRAINT categories_parent_category_id_fkey;
ALTER TABLE warehouses VALIDATE CONSTRAINT warehouses_country_code_fkey;
ALTER TABLE suppliers VALIDATE CONSTRAINT suppliers_country_code_fkey;

ANALYZE countries, categories, brands, warehouses, carriers, suppliers, products, product_price_history, promotions;
