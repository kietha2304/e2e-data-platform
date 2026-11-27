-- Unique keys and foreign keys.
--
-- The foreign keys are added NOT VALID, which is instant, and checked against
-- the loaded rows by the 91-*.sql sessions, which run side by side.

CREATE UNIQUE INDEX warehouses_code_key ON warehouses (code);
CREATE UNIQUE INDEX brands_name_key ON brands (name);
CREATE UNIQUE INDEX promotions_code_key ON promotions (code);

ALTER TABLE categories ADD CONSTRAINT categories_parent_category_id_fkey FOREIGN KEY (parent_category_id) REFERENCES categories (category_id) NOT VALID;
ALTER TABLE warehouses ADD CONSTRAINT warehouses_country_code_fkey FOREIGN KEY (country_code) REFERENCES countries (country_code) NOT VALID;
ALTER TABLE suppliers ADD CONSTRAINT suppliers_country_code_fkey FOREIGN KEY (country_code) REFERENCES countries (country_code) NOT VALID;
ALTER TABLE products ADD CONSTRAINT products_category_id_fkey FOREIGN KEY (category_id) REFERENCES categories (category_id) NOT VALID;
ALTER TABLE products ADD CONSTRAINT products_brand_id_fkey FOREIGN KEY (brand_id) REFERENCES brands (brand_id) NOT VALID;
ALTER TABLE products ADD CONSTRAINT products_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES suppliers (supplier_id) NOT VALID;
ALTER TABLE product_price_history ADD CONSTRAINT product_price_history_product_id_fkey FOREIGN KEY (product_id) REFERENCES products (product_id) NOT VALID;
ALTER TABLE customers ADD CONSTRAINT customers_country_code_fkey FOREIGN KEY (country_code) REFERENCES countries (country_code) NOT VALID;
ALTER TABLE customer_addresses ADD CONSTRAINT customer_addresses_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES customers (customer_id) NOT VALID;
ALTER TABLE customer_addresses ADD CONSTRAINT customer_addresses_country_code_fkey FOREIGN KEY (country_code) REFERENCES countries (country_code) NOT VALID;

-- Deleting an order takes everything that hangs off it along. A cart, a
-- review or a support ticket outlives the order and only loses its link.
ALTER TABLE orders ADD CONSTRAINT orders_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES customers (customer_id) NOT VALID;
ALTER TABLE orders ADD CONSTRAINT orders_shipping_address_id_fkey FOREIGN KEY (shipping_address_id) REFERENCES customer_addresses (address_id) NOT VALID;
ALTER TABLE orders ADD CONSTRAINT orders_promotion_id_fkey FOREIGN KEY (promotion_id) REFERENCES promotions (promotion_id) NOT VALID;
ALTER TABLE order_items ADD CONSTRAINT order_items_order_id_fkey FOREIGN KEY (order_id) REFERENCES orders (order_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE order_items ADD CONSTRAINT order_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES products (product_id) NOT VALID;
ALTER TABLE order_status_history ADD CONSTRAINT order_status_history_order_id_fkey FOREIGN KEY (order_id) REFERENCES orders (order_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE payments ADD CONSTRAINT payments_order_id_fkey FOREIGN KEY (order_id) REFERENCES orders (order_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE returns ADD CONSTRAINT returns_order_id_fkey FOREIGN KEY (order_id) REFERENCES orders (order_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE return_items ADD CONSTRAINT return_items_return_id_fkey FOREIGN KEY (return_id) REFERENCES returns (return_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE return_items ADD CONSTRAINT return_items_order_item_id_fkey FOREIGN KEY (order_item_id) REFERENCES order_items (order_item_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE refunds ADD CONSTRAINT refunds_payment_id_fkey FOREIGN KEY (payment_id) REFERENCES payments (payment_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE refunds ADD CONSTRAINT refunds_order_id_fkey FOREIGN KEY (order_id) REFERENCES orders (order_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE refunds ADD CONSTRAINT refunds_return_id_fkey FOREIGN KEY (return_id) REFERENCES returns (return_id) ON DELETE SET NULL NOT VALID;
ALTER TABLE shipments ADD CONSTRAINT shipments_order_id_fkey FOREIGN KEY (order_id) REFERENCES orders (order_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE shipments ADD CONSTRAINT shipments_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES warehouses (warehouse_id) NOT VALID;
ALTER TABLE shipments ADD CONSTRAINT shipments_carrier_id_fkey FOREIGN KEY (carrier_id) REFERENCES carriers (carrier_id) NOT VALID;
ALTER TABLE carts ADD CONSTRAINT carts_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES customers (customer_id) NOT VALID;
ALTER TABLE carts ADD CONSTRAINT carts_order_id_fkey FOREIGN KEY (order_id) REFERENCES orders (order_id) ON DELETE SET NULL NOT VALID;
ALTER TABLE cart_items ADD CONSTRAINT cart_items_cart_id_fkey FOREIGN KEY (cart_id) REFERENCES carts (cart_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE cart_items ADD CONSTRAINT cart_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES products (product_id) NOT VALID;

ALTER TABLE inventory_levels ADD CONSTRAINT inventory_levels_product_id_fkey FOREIGN KEY (product_id) REFERENCES products (product_id) NOT VALID;
ALTER TABLE inventory_levels ADD CONSTRAINT inventory_levels_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES warehouses (warehouse_id) NOT VALID;
ALTER TABLE inventory_movements ADD CONSTRAINT inventory_movements_product_id_fkey FOREIGN KEY (product_id) REFERENCES products (product_id) NOT VALID;
ALTER TABLE inventory_movements ADD CONSTRAINT inventory_movements_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES warehouses (warehouse_id) NOT VALID;
ALTER TABLE inventory_movements ADD CONSTRAINT inventory_movements_order_item_id_fkey FOREIGN KEY (order_item_id) REFERENCES order_items (order_item_id) ON DELETE SET NULL NOT VALID;
ALTER TABLE inventory_movements ADD CONSTRAINT inventory_movements_purchase_order_item_id_fkey FOREIGN KEY (purchase_order_item_id) REFERENCES purchase_order_items (purchase_order_item_id) NOT VALID;
ALTER TABLE purchase_orders ADD CONSTRAINT purchase_orders_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES suppliers (supplier_id) NOT VALID;
ALTER TABLE purchase_orders ADD CONSTRAINT purchase_orders_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES warehouses (warehouse_id) NOT VALID;
ALTER TABLE purchase_order_items ADD CONSTRAINT purchase_order_items_purchase_order_id_fkey FOREIGN KEY (purchase_order_id) REFERENCES purchase_orders (purchase_order_id) ON DELETE CASCADE NOT VALID;
ALTER TABLE purchase_order_items ADD CONSTRAINT purchase_order_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES products (product_id) NOT VALID;

ALTER TABLE product_reviews ADD CONSTRAINT product_reviews_product_id_fkey FOREIGN KEY (product_id) REFERENCES products (product_id) NOT VALID;
ALTER TABLE product_reviews ADD CONSTRAINT product_reviews_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES customers (customer_id) NOT VALID;
ALTER TABLE product_reviews ADD CONSTRAINT product_reviews_order_item_id_fkey FOREIGN KEY (order_item_id) REFERENCES order_items (order_item_id) ON DELETE SET NULL NOT VALID;
ALTER TABLE support_tickets ADD CONSTRAINT support_tickets_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES customers (customer_id) NOT VALID;
ALTER TABLE support_tickets ADD CONSTRAINT support_tickets_order_id_fkey FOREIGN KEY (order_id) REFERENCES orders (order_id) ON DELETE SET NULL NOT VALID;
