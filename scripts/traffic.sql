-- One round of simulated shop activity. The traffic service runs it in a loop
-- to stand in for the application that writes to the production database.
--
-- A round moves the shop on by about one order: carts fill up, some are checked
-- out, orders get paid, packed, shipped and delivered, a few are cancelled or
-- returned, stock goes out and is bought again, and now and then a customer,
-- a product or a price changes. Between them the steps produce every kind of
-- change the pipelines handle:
--   inserts       in every table that grows
--   updates       orders, payments, shipments, returns, stock levels, tickets ...
--   hard deletes  abandoned orders with everything attached, removed cart
--                 lines, purged carts, shipments of cancelled orders
--   soft deletes  customers and products being deactivated
--
-- Rows are picked by id or through the partial indexes on "open" rows, never
-- by sorting a large table, so a round stays quick on a million orders.
DO $$
DECLARE
  v_max_customer BIGINT;
  v_max_product BIGINT;
  v_max_order BIGINT;
  v_recent BIGINT; -- how many of the newest orders count as recent
  v_pick BIGINT;
  v_customer BIGINT;
  v_cart BIGINT;
  v_order BIGINT;
  v_address BIGINT;
  v_payment BIGINT;
  v_shipment BIGINT;
  v_return BIGINT;
  v_po BIGINT;
  v_product BIGINT;
  v_supplier BIGINT;
  v_warehouse BIGINT;
  v_carrier BIGINT;
  v_ticket BIGINT;
  v_channel TEXT;
  v_country TEXT;
  v_region TEXT;
  v_status TEXT;
  v_tax_rate NUMERIC;
  v_subtotal NUMERIC;
  v_discount NUMERIC;
  v_shipping NUMERIC;
  v_total NUMERIC;
  v_amount NUMERIC;
  v_price NUMERIC;
  v_promo promotions%ROWTYPE;
  v_days INT;
  v_count INT;
  v_n INT;
  n_carts INT := 0;
  n_orders INT := 0;
  n_paid INT := 0;
  n_shipped INT := 0;
  n_delivered INT := 0;
  v_extra TEXT := '';
BEGIN
  SELECT MAX(customer_id) INTO v_max_customer FROM customers;
  SELECT MAX(product_id) INTO v_max_product FROM products;
  SELECT MAX(order_id) INTO v_max_order FROM orders;
  v_recent := GREATEST(50, LEAST(90000, v_max_order / 12));

  -- ------------------------------------------------------------------ carts
  -- Two to four customers start filling a cart. Half of them are regulars.
  FOR n IN 1..(2 + FLOOR(RANDOM() * 3)::INT) LOOP
    v_pick := 1 + FLOOR(RANDOM() * v_max_customer)::BIGINT;
    IF RANDOM() < 0.5 THEN
      v_pick := LEAST(v_max_customer, (v_pick / 20) * 20 + 1 + FLOOR(RANDOM() * 3)::INT);
    END IF;
    SELECT customer_id INTO v_customer FROM customers WHERE customer_id = v_pick AND is_active;
    CONTINUE WHEN NOT FOUND;

    INSERT INTO carts (customer_id, status, channel)
    VALUES (v_customer, 'open', CASE WHEN RANDOM() < 0.6 THEN 'web' ELSE 'mobile_app' END)
    RETURNING cart_id INTO v_cart;
    -- Popular products are picked far more often, as in the seeded history.
    FOR m IN 1..(1 + FLOOR(POWER(RANDOM(), 1.6) * 4)::INT) LOOP
      v_product := 1 + ((1 + FLOOR(v_max_product * POWER(RANDOM(), 2.2))::BIGINT) * 7919) % v_max_product;
      INSERT INTO cart_items (cart_id, product_id, quantity, unit_price)
      SELECT v_cart, p.product_id, 1 + FLOOR(POWER(RANDOM(), 3) * 3)::INT, p.unit_price
      FROM products AS p
      WHERE p.product_id = v_product AND p.is_active
        AND NOT EXISTS (SELECT 1 FROM cart_items AS ci WHERE ci.cart_id = v_cart AND ci.product_id = v_product);
    END LOOP;
    IF EXISTS (SELECT 1 FROM cart_items WHERE cart_id = v_cart) THEN
      n_carts := n_carts + 1;
    ELSE
      DELETE FROM carts WHERE cart_id = v_cart;
    END IF;
  END LOOP;

  -- Now and then a customer takes a product out of an open cart again.
  IF RANDOM() < 0.25 THEN
    DELETE FROM cart_items
    WHERE cart_item_id = (
      SELECT ci.cart_item_id
      FROM (SELECT cart_id FROM carts WHERE status = 'open' ORDER BY created_at DESC LIMIT 1 OFFSET FLOOR(RANDOM() * 10)::INT) AS c
      JOIN cart_items AS ci USING (cart_id)
      WHERE (SELECT COUNT(*) FROM cart_items AS other WHERE other.cart_id = c.cart_id) > 1
      LIMIT 1);
    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count > 0 THEN v_extra := v_extra || ', 1 cart line removed'; END IF;
  END IF;

  -- A cart nobody touched for a day is abandoned, and carts are purged after 30 days.
  UPDATE carts SET status = 'abandoned'
  WHERE cart_id IN (SELECT cart_id FROM carts WHERE status = 'open' AND created_at < NOW() - INTERVAL '1 day'
                    ORDER BY created_at LIMIT 30);
  DELETE FROM carts
  WHERE cart_id IN (SELECT cart_id FROM (SELECT cart_id, created_at FROM carts ORDER BY cart_id LIMIT 20) AS oldest
                    WHERE created_at < NOW() - INTERVAL '30 days');
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count > 0 THEN v_extra := v_extra || ', ' || v_count || ' old cart(s) purged'; END IF;

  -- --------------------------------------------------------------- checkout
  -- Zero to two carts are checked out, and one round in ten an order arrives
  -- from the marketplace, which has no cart.
  v_n := CASE WHEN RANDOM() < 0.35 THEN 0 WHEN RANDOM() < 0.75 THEN 1 ELSE 2 END;
  FOR n IN 1..(v_n + CASE WHEN RANDOM() < 0.10 THEN 1 ELSE 0 END) LOOP
    v_cart := NULL;
    IF n <= v_n THEN
      SELECT c.cart_id, c.customer_id, c.channel INTO v_cart, v_customer, v_channel
      FROM carts AS c
      WHERE c.status = 'open' AND c.created_at < NOW() - INTERVAL '1 minute'
      ORDER BY c.created_at DESC LIMIT 1 OFFSET FLOOR(RANDOM() * 15)::INT;
      CONTINUE WHEN NOT FOUND;
    ELSE
      v_pick := 1 + FLOOR(RANDOM() * v_max_customer)::BIGINT;
      SELECT customer_id, 'marketplace' INTO v_customer, v_channel FROM customers WHERE customer_id = v_pick AND is_active;
      CONTINUE WHEN NOT FOUND;
    END IF;

    -- Usually the default address; sometimes another one the customer saved.
    IF RANDOM() < 0.3 THEN
      SELECT a.address_id, a.country_code INTO v_address, v_country
      FROM customer_addresses AS a WHERE a.customer_id = v_customer ORDER BY a.is_default LIMIT 1;
    ELSE
      SELECT a.address_id, a.country_code INTO v_address, v_country
      FROM customer_addresses AS a WHERE a.customer_id = v_customer ORDER BY a.is_default DESC LIMIT 1;
    END IF;
    CONTINUE WHEN v_address IS NULL;
    SELECT tax_rate INTO v_tax_rate FROM countries WHERE country_code = v_country;

    INSERT INTO orders (customer_id, shipping_address_id, channel, status)
    VALUES (v_customer, v_address, v_channel, 'pending')
    RETURNING order_id INTO v_order;

    IF v_cart IS NOT NULL THEN
      INSERT INTO order_items (order_id, product_id, quantity, unit_price)
      SELECT v_order, product_id, quantity, unit_price FROM cart_items WHERE cart_id = v_cart;
      UPDATE carts SET status = 'converted', order_id = v_order WHERE cart_id = v_cart;
    ELSE
      FOR m IN 1..(1 + FLOOR(RANDOM() * 3)::INT) LOOP
        v_product := 1 + ((1 + FLOOR(v_max_product * POWER(RANDOM(), 2.2))::BIGINT) * 7919) % v_max_product;
        INSERT INTO order_items (order_id, product_id, quantity, unit_price)
        SELECT v_order, p.product_id, 1 + FLOOR(POWER(RANDOM(), 3) * 3)::INT, p.unit_price
        FROM products AS p
        WHERE p.product_id = v_product AND p.is_active
          AND NOT EXISTS (SELECT 1 FROM order_items AS oi WHERE oi.order_id = v_order AND oi.product_id = v_product);
      END LOOP;
    END IF;

    SELECT SUM(quantity * unit_price) INTO v_subtotal FROM order_items WHERE order_id = v_order;
    IF v_subtotal IS NULL THEN
      DELETE FROM orders WHERE order_id = v_order;
      CONTINUE;
    END IF;

    -- One customer in five enters a code that is running today. It counts only
    -- if the order reaches the promotion's minimum.
    v_promo := NULL;
    IF RANDOM() < 0.22 THEN
      SELECT * INTO v_promo FROM promotions
      WHERE is_active AND CURRENT_DATE BETWEEN starts_on AND ends_on AND min_order_amount <= v_subtotal
      ORDER BY RANDOM() LIMIT 1;
    END IF;
    IF v_promo.promotion_id IS NOT NULL AND v_promo.discount_type <> 'free_shipping' THEN
      UPDATE order_items
      SET discount_amount = CASE v_promo.discount_type
            WHEN 'percent' THEN ROUND(quantity * unit_price * v_promo.discount_value / 100, 2)
            ELSE ROUND(v_promo.discount_value * quantity * unit_price / v_subtotal, 2) END
      WHERE order_id = v_order;
    END IF;
    SELECT SUM(discount_amount) INTO v_discount FROM order_items WHERE order_id = v_order;

    -- Free from $75 of goods or with a free-shipping code; otherwise the
    -- customer chooses standard, express or economy.
    v_shipping := CASE WHEN v_promo.discount_type = 'free_shipping' OR v_subtotal - v_discount >= 75 THEN 0
                       WHEN RANDOM() < 0.14 THEN 12.99 WHEN RANDOM() < 0.06 THEN 3.99 ELSE 5.99 END;
    UPDATE orders
    SET promotion_id = v_promo.promotion_id,
        subtotal_amount = v_subtotal,
        discount_amount = v_discount,
        shipping_amount = v_shipping,
        tax_amount = ROUND((v_subtotal - v_discount) * v_tax_rate, 2),
        total_amount = v_subtotal - v_discount + v_shipping + ROUND((v_subtotal - v_discount) * v_tax_rate, 2)
    WHERE order_id = v_order;
    INSERT INTO order_status_history (order_id, status) VALUES (v_order, 'pending');
    n_orders := n_orders + 1;
  END LOOP;

  -- --------------------------------------------------------------- payments
  -- Recent orders get paid. One attempt in twenty is declined, and the customer
  -- tries again in a later round. One order in fifty is never paid at all.
  FOR v_order, v_total, v_shipping, v_country, v_region IN
    SELECT o.order_id, o.total_amount, o.shipping_amount, a.country_code, k.region
    FROM orders AS o
    JOIN customer_addresses AS a ON a.address_id = o.shipping_address_id
    JOIN countries AS k ON k.country_code = a.country_code
    WHERE o.status = 'pending' AND o.order_id % 50 <> 7
      AND o.ordered_at BETWEEN NOW() - INTERVAL '30 minutes' AND NOW() - INTERVAL '10 seconds'
    ORDER BY o.order_id LIMIT 4
  LOOP
    CONTINUE WHEN RANDOM() < 0.15;
    IF RANDOM() < 0.05 THEN
      INSERT INTO payments (order_id, method, amount, status)
      VALUES (v_order, 'card', v_total, 'failed');
      v_extra := v_extra || ', 1 payment declined';
      CONTINUE;
    END IF;

    INSERT INTO payments (order_id, method, amount, status, paid_at)
    VALUES (v_order,
            CASE WHEN RANDOM() < 0.58 THEN 'card' WHEN RANDOM() < 0.52 THEN 'wallet'
                 WHEN RANDOM() < 0.60 THEN 'bank_transfer' ELSE 'cash_on_delivery' END,
            v_total, 'captured', NOW());
    UPDATE orders SET status = 'paid' WHERE order_id = v_order;
    INSERT INTO order_status_history (order_id, status) VALUES (v_order, 'paid');

    -- The warehouse for the destination gets a packing request, with a carrier
    -- to match what the customer paid for shipping.
    v_warehouse := CASE WHEN v_country IN ('GB', 'IE') THEN 3 WHEN v_region = 'AMER' THEN 1
                        WHEN v_region = 'EMEA' THEN 2 ELSE 4 END;
    v_carrier := CASE WHEN v_shipping = 12.99 THEN 7
                      WHEN v_shipping = 3.99 THEN 8
                      WHEN v_warehouse = 1 THEN CASE WHEN RANDOM() < 0.55 THEN 1 ELSE 2 END
                      WHEN v_warehouse = 2 THEN CASE WHEN RANDOM() < 0.80 THEN 3 ELSE 4 END
                      WHEN v_warehouse = 3 THEN CASE WHEN RANDOM() < 0.80 THEN 4 ELSE 3 END
                      ELSE CASE WHEN RANDOM() < 0.55 THEN 5 ELSE 6 END END;
    SELECT delivery_days INTO v_days FROM carriers WHERE carrier_id = v_carrier;
    INSERT INTO shipments (order_id, warehouse_id, carrier_id, tracking_number, status, promised_delivery_date)
    VALUES (v_order, v_warehouse, v_carrier, 'TRK' || v_carrier || LPAD(v_order::TEXT, 9, '0') || '1', 'preparing',
            (NOW() + INTERVAL '2 days' + v_days * INTERVAL '1 day')::DATE);
    UPDATE inventory_levels AS l
    SET quantity_reserved = l.quantity_reserved + i.quantity
    FROM order_items AS i
    WHERE i.order_id = v_order AND l.product_id = i.product_id AND l.warehouse_id = v_warehouse;
    n_paid := n_paid + 1;
  END LOOP;

  -- An unpaid order the customer walked away from is deleted, with its lines,
  -- its status history and any declined payment.
  IF RANDOM() < 0.2 THEN
    SELECT order_id INTO v_order FROM orders
    WHERE status = 'pending' AND ordered_at < NOW() - INTERVAL '30 minutes'
    ORDER BY order_id LIMIT 1;
    IF FOUND THEN
      UPDATE carts SET status = 'abandoned' WHERE order_id = v_order;
      DELETE FROM orders WHERE order_id = v_order;
      v_extra := v_extra || ', 1 unpaid order deleted';
    END IF;
  END IF;

  -- ----------------------------------------------------- shipping, delivery
  -- The oldest packing requests whose goods are all in stock go out. Stock
  -- leaves the warehouse with the first parcel of an order.
  FOR v_shipment, v_order, v_warehouse, v_status IN
    SELECT s.shipment_id, s.order_id, s.warehouse_id, o.status
    FROM shipments AS s JOIN orders AS o USING (order_id)
    WHERE s.status = 'preparing'
      AND (o.status <> 'paid' OR NOT EXISTS (
            SELECT 1 FROM order_items AS i
            JOIN inventory_levels AS l ON l.product_id = i.product_id AND l.warehouse_id = s.warehouse_id
            WHERE i.order_id = s.order_id AND l.quantity_on_hand < i.quantity))
    ORDER BY s.shipment_id
    LIMIT CASE WHEN RANDOM() < 0.25 THEN 0 WHEN RANDOM() < 0.67 THEN 1 ELSE 2 END
  LOOP
    UPDATE shipments
    SET status = 'in_transit', shipped_at = NOW(), shipping_cost = ROUND((3 + 6 * RANDOM())::NUMERIC, 2)
    WHERE shipment_id = v_shipment;
    IF v_status = 'paid' THEN
      UPDATE orders SET status = 'shipped' WHERE order_id = v_order;
      INSERT INTO order_status_history (order_id, status) VALUES (v_order, 'shipped');
      UPDATE inventory_levels AS l
      SET quantity_on_hand = l.quantity_on_hand - i.quantity,
          quantity_reserved = GREATEST(0, l.quantity_reserved - i.quantity)
      FROM order_items AS i
      WHERE i.order_id = v_order AND l.product_id = i.product_id AND l.warehouse_id = v_warehouse;
      INSERT INTO inventory_movements (product_id, warehouse_id, movement_type, quantity, order_item_id)
      SELECT product_id, v_warehouse, 'sale', -quantity, order_item_id FROM order_items WHERE order_id = v_order;
    END IF;
    n_shipped := n_shipped + 1;
  END LOOP;

  -- The parcels longest on the road arrive. The order is delivered once all of them have.
  FOR v_shipment, v_order IN
    SELECT shipment_id, order_id FROM shipments
    WHERE status = 'in_transit'
    ORDER BY shipment_id
    LIMIT CASE WHEN RANDOM() < 0.25 THEN 0 WHEN RANDOM() < 0.67 THEN 1 ELSE 2 END
  LOOP
    UPDATE shipments SET status = 'delivered', delivered_at = NOW() WHERE shipment_id = v_shipment;
    IF NOT EXISTS (SELECT 1 FROM shipments WHERE order_id = v_order AND status <> 'delivered') THEN
      UPDATE orders SET status = 'delivered' WHERE order_id = v_order AND status = 'shipped';
      IF FOUND THEN
        INSERT INTO order_status_history (order_id, status) VALUES (v_order, 'delivered');
      END IF;
    END IF;
    n_delivered := n_delivered + 1;
  END LOOP;

  -- ---------------------------------------------------------- cancellations
  -- A paid order is cancelled before it ships: the stock is released, the
  -- packing request is withdrawn and the payment is refunded.
  IF RANDOM() < 0.035 THEN
    SELECT order_id, total_amount INTO v_order, v_total FROM orders
    WHERE status = 'paid' ORDER BY order_id DESC LIMIT 1 OFFSET FLOOR(RANDOM() * 40)::INT;
    IF FOUND THEN
      UPDATE orders SET status = 'cancelled' WHERE order_id = v_order;
      INSERT INTO order_status_history (order_id, status) VALUES (v_order, 'cancelled');
      UPDATE inventory_levels AS l
      SET quantity_reserved = GREATEST(0, l.quantity_reserved - i.quantity)
      FROM order_items AS i, shipments AS s
      WHERE i.order_id = v_order AND s.order_id = v_order
        AND l.product_id = i.product_id AND l.warehouse_id = s.warehouse_id;
      DELETE FROM shipments WHERE order_id = v_order AND status = 'preparing';
      INSERT INTO refunds (payment_id, order_id, amount, reason, status)
      SELECT payment_id, v_order, amount, 'cancellation', 'pending'
      FROM payments WHERE order_id = v_order AND status = 'captured' LIMIT 1;
      v_extra := v_extra || ', 1 order cancelled';
    END IF;
  END IF;

  -- ---------------------------------------------------------------- returns
  -- A customer asks to send back part of a recently delivered order.
  IF RANDOM() < 0.075 THEN
    v_pick := v_max_order - FLOOR(RANDOM() * v_recent)::BIGINT;
    IF EXISTS (SELECT 1 FROM orders WHERE order_id = v_pick AND status = 'delivered')
       AND NOT EXISTS (SELECT 1 FROM returns WHERE order_id = v_pick) THEN
      INSERT INTO returns (order_id, status, reason)
      VALUES (v_pick, 'requested',
              (ARRAY['changed_mind', 'changed_mind', 'not_as_described', 'not_as_described', 'damaged', 'wrong_item',
                     'arrived_late'])[1 + FLOOR(RANDOM() * 7)::INT])
      RETURNING return_id INTO v_return;
      INSERT INTO return_items (return_id, order_item_id, quantity, condition)
      SELECT v_return, order_item_id, 1 + FLOOR(RANDOM() * quantity)::INT,
             (ARRAY['new', 'new', 'opened', 'opened', 'damaged'])[1 + FLOOR(RANDOM() * 5)::INT]
      FROM (SELECT order_item_id, quantity, ROW_NUMBER() OVER (ORDER BY order_item_id) AS line_no
            FROM order_items WHERE order_id = v_pick) AS lines
      WHERE line_no = 1 OR RANDOM() < 0.35;
      v_extra := v_extra || ', 1 return requested';
    END IF;
  END IF;

  -- Open returns move on a step: decided, then received back, then refunded.
  IF RANDOM() < 0.08 THEN
    UPDATE returns SET status = CASE WHEN RANDOM() < 0.06 THEN 'rejected' ELSE 'approved' END
    WHERE return_id = (SELECT return_id FROM returns WHERE status = 'requested' ORDER BY return_id LIMIT 1);
  END IF;
  IF RANDOM() < 0.08 THEN
    SELECT r.return_id, s.warehouse_id INTO v_return, v_warehouse
    FROM returns AS r
    JOIN LATERAL (SELECT warehouse_id FROM shipments WHERE order_id = r.order_id ORDER BY shipment_id LIMIT 1) AS s ON TRUE
    WHERE r.status = 'approved' ORDER BY r.return_id LIMIT 1;
    IF FOUND THEN
      UPDATE returns SET status = 'received', received_at = NOW() WHERE return_id = v_return;
      -- Goods that are not damaged go back on the shelf.
      UPDATE inventory_levels AS l
      SET quantity_on_hand = l.quantity_on_hand + ri.quantity
      FROM return_items AS ri JOIN order_items AS i USING (order_item_id)
      WHERE ri.return_id = v_return AND ri.condition <> 'damaged'
        AND l.product_id = i.product_id AND l.warehouse_id = v_warehouse;
      INSERT INTO inventory_movements (product_id, warehouse_id, movement_type, quantity, order_item_id)
      SELECT i.product_id, v_warehouse, 'return', ri.quantity, ri.order_item_id
      FROM return_items AS ri JOIN order_items AS i USING (order_item_id)
      WHERE ri.return_id = v_return AND ri.condition <> 'damaged';
      v_extra := v_extra || ', 1 return received';
    END IF;
  END IF;
  IF RANDOM() < 0.08 THEN
    SELECT r.return_id, r.order_id INTO v_return, v_order
    FROM returns AS r WHERE r.status = 'received' ORDER BY r.return_id LIMIT 1;
    IF FOUND THEN
      -- The goods net of discount, plus the tax on them, capped at what was paid.
      SELECT LEAST(p.amount, ROUND(SUM(ri.quantity * (i.quantity * i.unit_price - i.discount_amount) / i.quantity)
                                   * (1 + o.tax_amount / NULLIF(o.subtotal_amount - o.discount_amount, 0)), 2)),
             p.payment_id
      INTO v_amount, v_payment
      FROM return_items AS ri
      JOIN order_items AS i USING (order_item_id)
      JOIN orders AS o ON o.order_id = i.order_id
      JOIN payments AS p ON p.order_id = o.order_id AND p.status IN ('captured', 'partially_refunded')
      WHERE ri.return_id = v_return
      GROUP BY p.payment_id, p.amount, o.tax_amount, o.subtotal_amount, o.discount_amount
      LIMIT 1;
      UPDATE returns SET status = 'refunded' WHERE return_id = v_return;
      IF v_amount > 0 THEN
        INSERT INTO refunds (payment_id, order_id, return_id, amount, reason, status)
        VALUES (v_payment, v_order, v_return, v_amount, 'return', 'pending');
      END IF;
    END IF;
  END IF;

  -- The payment provider confirms refunds that were waiting.
  FOR v_pick, v_payment IN
    SELECT refund_id, payment_id FROM refunds WHERE status = 'pending' ORDER BY refund_id LIMIT 2
  LOOP
    UPDATE refunds SET status = 'completed', refunded_at = NOW() WHERE refund_id = v_pick;
    UPDATE payments AS p
    SET status = CASE WHEN r.refunded >= p.amount THEN 'refunded' ELSE 'partially_refunded' END
    FROM (SELECT SUM(amount) AS refunded FROM refunds WHERE payment_id = v_payment AND status = 'completed') AS r
    WHERE p.payment_id = v_payment;
  END LOOP;

  -- ------------------------------------------------------------- purchasing
  -- A delivery from a supplier arrives. One line in eight comes short.
  IF RANDOM() < 0.15 THEN
    SELECT purchase_order_id, warehouse_id INTO v_po, v_warehouse FROM purchase_orders
    WHERE status = 'sent' AND expected_at < NOW() + INTERVAL '1 day'
    ORDER BY expected_at LIMIT 1;
    IF FOUND THEN
      UPDATE purchase_order_items
      SET quantity_received = CASE WHEN RANDOM() < 0.12 THEN FLOOR(quantity_ordered * (0.6 + 0.35 * RANDOM()))::INT
                                   ELSE quantity_ordered END
      WHERE purchase_order_id = v_po;
      UPDATE purchase_orders AS po
      SET received_at = NOW(),
          status = CASE WHEN EXISTS (SELECT 1 FROM purchase_order_items AS i
                                     WHERE i.purchase_order_id = v_po AND i.quantity_received < i.quantity_ordered)
                        THEN 'partially_received' ELSE 'received' END
      WHERE po.purchase_order_id = v_po;
      UPDATE inventory_levels AS l
      SET quantity_on_hand = l.quantity_on_hand + i.quantity_received
      FROM purchase_order_items AS i
      WHERE i.purchase_order_id = v_po AND i.quantity_received > 0
        AND l.product_id = i.product_id AND l.warehouse_id = v_warehouse;
      INSERT INTO inventory_movements (product_id, warehouse_id, movement_type, quantity, purchase_order_item_id)
      SELECT product_id, v_warehouse, 'purchase_receipt', quantity_received, purchase_order_item_id
      FROM purchase_order_items WHERE purchase_order_id = v_po AND quantity_received > 0;
      v_extra := v_extra || ', 1 delivery received';
    END IF;
  END IF;

  -- A buyer reorders what is running low from one supplier for one warehouse,
  -- unless an order to that supplier is already on its way there.
  IF RANDOM() < 0.15 THEN
    v_pick := 1 + FLOOR(RANDOM() * (SELECT MAX(supplier_id) FROM suppliers))::BIGINT;
    SELECT supplier_id, lead_time_days INTO v_supplier, v_days FROM suppliers
    WHERE supplier_id = v_pick AND is_active;
    v_warehouse := 1 + FLOOR(RANDOM() * 4)::INT;
    IF FOUND AND NOT EXISTS (SELECT 1 FROM purchase_orders
                             WHERE supplier_id = v_supplier AND warehouse_id = v_warehouse AND status = 'sent') THEN
      INSERT INTO purchase_orders (supplier_id, warehouse_id, status, expected_at)
      VALUES (v_supplier, v_warehouse, 'sent', NOW() + v_days * INTERVAL '1 day')
      RETURNING purchase_order_id INTO v_po;
      INSERT INTO purchase_order_items (purchase_order_id, product_id, quantity_ordered, unit_cost)
      SELECT v_po, p.product_id, GREATEST(1, l.reorder_quantity), p.unit_cost
      FROM products AS p
      JOIN inventory_levels AS l ON l.product_id = p.product_id AND l.warehouse_id = v_warehouse
      WHERE p.supplier_id = v_supplier AND p.is_active AND l.quantity_on_hand <= l.reorder_point
      ORDER BY l.quantity_on_hand - l.reorder_point
      LIMIT 40;
      GET DIAGNOSTICS v_count = ROW_COUNT;
      IF v_count = 0 THEN
        DELETE FROM purchase_orders WHERE purchase_order_id = v_po;
      ELSE
        v_extra := v_extra || ', 1 purchase order sent';
      END IF;
    END IF;
  END IF;

  -- A stock count corrects the books by a unit or two.
  IF RANDOM() < 0.03 THEN
    v_product := 1 + FLOOR(RANDOM() * v_max_product)::BIGINT;
    v_warehouse := 1 + FLOOR(RANDOM() * 4)::INT;
    v_n := CASE WHEN RANDOM() < 0.6 THEN -1 ELSE 1 + FLOOR(RANDOM() * 2)::INT END;
    UPDATE inventory_levels SET quantity_on_hand = quantity_on_hand + v_n
    WHERE product_id = v_product AND warehouse_id = v_warehouse AND quantity_on_hand + v_n >= 0;
    IF FOUND THEN
      INSERT INTO inventory_movements (product_id, warehouse_id, movement_type, quantity)
      VALUES (v_product, v_warehouse, 'adjustment', v_n);
      v_extra := v_extra || ', 1 stock adjustment';
    END IF;
  END IF;

  -- -------------------------------------------------------------- customers
  -- A new customer signs up and saves an address.
  IF RANDOM() < 0.20 THEN
    INSERT INTO customers (email, full_name, phone, country_code, segment, signup_channel, marketing_opt_in)
    SELECT LOWER(first_name) || '.' || LOWER(REGEXP_REPLACE(last_name, '[^A-Za-z]', '', 'g'))
             || (EXTRACT(EPOCH FROM CLOCK_TIMESTAMP()) * 1000)::BIGINT || '@example.com',
           first_name || ' ' || last_name,
           CASE WHEN RANDOM() < 0.8 THEN '+1 555 ' || LPAD(FLOOR(RANDOM() * 10000000)::TEXT, 7, '0') END,
           country_code,
           CASE WHEN RANDOM() < 0.12 THEN 'business' ELSE 'consumer' END,
           (ARRAY['organic', 'organic', 'paid_search', 'paid_search', 'social', 'referral', 'email'])[1 + FLOOR(RANDOM() * 7)::INT],
           RANDOM() < 0.55
    FROM (
      SELECT (ARRAY['Alex', 'Sam', 'Jordan', 'Taylor', 'Morgan', 'Casey', 'Riley', 'Jamie', 'Avery', 'Quinn', 'Emma', 'Liam',
                    'Olivia', 'Noah', 'Mia', 'Lucas', 'Sofia', 'Hana', 'Minh', 'Priya'])[1 + FLOOR(RANDOM() * 20)::INT] AS first_name,
             (ARRAY['Nguyen', 'Tran', 'Smith', 'Johnson', 'Garcia', 'Kim', 'Tanaka', 'Muller', 'Rossi', 'Dubois', 'Jansen',
                    'Andersson', 'Nowak', 'Silva', 'Singh', 'Patel', 'Wilson', 'Murphy', 'Khan', 'Dlamini'])[1 + FLOOR(RANDOM() * 20)::INT] AS last_name,
             (SELECT country_code FROM countries ORDER BY RANDOM() LIMIT 1) AS country_code
    ) AS person
    RETURNING customer_id, country_code INTO v_customer, v_country;
    INSERT INTO customer_addresses (customer_id, label, line1, city, postal_code, country_code, is_default)
    VALUES (v_customer, 'home', (1 + FLOOR(RANDOM() * 220))::INT || ' ' ||
              (ARRAY['Oak Street', 'Maple Avenue', 'High Street', 'Station Road', 'Park Road', 'Mill Lane'])[1 + FLOOR(RANDOM() * 6)::INT],
            'New Town', LPAD(FLOOR(10000 + RANDOM() * 89999)::TEXT, 5, '0'), v_country, TRUE);
    v_extra := v_extra || ', 1 customer signed up';
  END IF;

  -- A customer edits their profile, saves another address, or closes the account.
  IF RANDOM() < 0.20 THEN
    v_pick := 1 + FLOOR(RANDOM() * v_max_customer)::BIGINT;
    UPDATE customers
    SET marketing_opt_in = NOT marketing_opt_in,
        segment = CASE WHEN RANDOM() < 0.2 THEN CASE segment WHEN 'consumer' THEN 'business' ELSE 'consumer' END ELSE segment END
    WHERE customer_id = v_pick AND is_active;
    IF FOUND THEN v_extra := v_extra || ', 1 customer updated'; END IF;
  END IF;
  IF RANDOM() < 0.05 THEN
    v_pick := 1 + FLOOR(RANDOM() * v_max_customer)::BIGINT;
    INSERT INTO customer_addresses (customer_id, label, line1, city, postal_code, country_code, is_default)
    SELECT customer_id, 'other', (1 + FLOOR(RANDOM() * 220))::INT || ' Bridge Street', 'New Town',
           LPAD(FLOOR(10000 + RANDOM() * 89999)::TEXT, 5, '0'), country_code, FALSE
    FROM customers WHERE customer_id = v_pick AND is_active;
    IF FOUND THEN v_extra := v_extra || ', 1 address added'; END IF;
  END IF;
  IF RANDOM() < 0.01 THEN
    v_pick := 1 + FLOOR(RANDOM() * v_max_customer)::BIGINT;
    UPDATE customers SET is_active = FALSE WHERE customer_id = v_pick AND is_active;
    IF FOUND THEN v_extra := v_extra || ', 1 account closed'; END IF;
  END IF;

  -- -------------------------------------------------------------- catalogue
  -- A price moves by up to 10% either way, and the change is recorded.
  IF RANDOM() < 0.10 THEN
    v_product := 1 + FLOOR(RANDOM() * v_max_product)::BIGINT;
    SELECT unit_price INTO v_price FROM products WHERE product_id = v_product AND is_active;
    IF FOUND THEN
      v_amount := FLOOR(GREATEST(2, v_price * (0.9 + 0.2 * RANDOM()))) + 0.99;
      IF v_amount <> v_price THEN
        UPDATE products SET unit_price = v_amount WHERE product_id = v_product;
        INSERT INTO product_price_history (product_id, old_price, new_price) VALUES (v_product, v_price, v_amount);
        v_extra := v_extra || ', 1 price changed';
      END IF;
    END IF;
  END IF;
  -- A new product is listed, like an existing one, and gets a stock row in every warehouse.
  IF RANDOM() < 0.02 THEN
    v_pick := 1 + FLOOR(RANDOM() * v_max_product)::BIGINT;
    INSERT INTO products (sku, name, category_id, brand_id, supplier_id, unit_price, unit_cost)
    SELECT 'SKU-N' || (EXTRACT(EPOCH FROM CLOCK_TIMESTAMP()) * 1000)::BIGINT,
           REGEXP_REPLACE(name, ' [0-9]+$', '') || ' ' || (100 + FLOOR(RANDOM() * 900))::INT,
           category_id, brand_id, supplier_id, unit_price, unit_cost
    FROM products WHERE product_id = v_pick
    RETURNING product_id INTO v_product;
    IF FOUND THEN
      INSERT INTO inventory_levels (product_id, warehouse_id)
      SELECT v_product, warehouse_id FROM warehouses;
      v_extra := v_extra || ', 1 product listed';
    END IF;
  END IF;
  IF RANDOM() < 0.005 THEN
    v_pick := 1 + FLOOR(RANDOM() * v_max_product)::BIGINT;
    UPDATE products SET is_active = FALSE WHERE product_id = v_pick AND is_active;
    IF FOUND THEN v_extra := v_extra || ', 1 product retired'; END IF;
  END IF;
  -- Marketing launches a short promotion.
  IF RANDOM() < 0.01 THEN
    INSERT INTO promotions (code, description, discount_type, discount_value, min_order_amount, starts_on, ends_on)
    SELECT 'SAVE' || pct || '-N' || (EXTRACT(EPOCH FROM CLOCK_TIMESTAMP()))::BIGINT, pct || '% off the goods', 'percent', pct, 0,
           CURRENT_DATE, CURRENT_DATE + 3 + FLOOR(RANDOM() * 12)::INT
    FROM (SELECT (ARRAY[5, 10, 15, 20])[1 + FLOOR(RANDOM() * 4)::INT] AS pct) AS x;
    v_extra := v_extra || ', 1 promotion launched';
  END IF;

  -- ---------------------------------------------------------------- service
  -- A customer reviews a product from a recently delivered order.
  IF RANDOM() < 0.05 THEN
    v_pick := v_max_order - FLOOR(RANDOM() * v_recent)::BIGINT;
    INSERT INTO product_reviews (product_id, customer_id, order_item_id, rating, title, body, status)
    SELECT i.product_id, o.customer_id, i.order_item_id, r.rating,
           (ARRAY['Very disappointed', 'Below expectations', 'It is okay', 'Pretty good', 'Excellent'])[r.rating],
           (ARRAY['Arrived in poor condition and did not work as described.',
                  'Quality is lower than the photos suggest.',
                  'Nothing special, but it does what it should.',
                  'Good quality and it arrived on time.',
                  'Great quality, fast delivery, and it looks even better in person.'])[r.rating],
           'pending'
    FROM orders AS o
    JOIN order_items AS i USING (order_id)
    CROSS JOIN (SELECT (ARRAY[1, 2, 3, 4, 4, 4, 5, 5, 5, 5, 5, 5])[1 + FLOOR(RANDOM() * 12)::INT] AS rating) AS r
    WHERE o.order_id = v_pick AND o.status = 'delivered'
      AND NOT EXISTS (SELECT 1 FROM product_reviews AS pr WHERE pr.order_item_id = i.order_item_id)
    LIMIT 1;
    IF FOUND THEN v_extra := v_extra || ', 1 review written'; END IF;
  END IF;
  -- A moderator goes through the newest review that is waiting.
  IF RANDOM() < 0.05 THEN
    UPDATE product_reviews SET status = CASE WHEN RANDOM() < 0.04 THEN 'hidden' ELSE 'published' END
    WHERE review_id = (SELECT review_id FROM product_reviews WHERE status = 'pending' ORDER BY review_id DESC LIMIT 1);
  END IF;

  -- A customer writes to support about a recent order.
  IF RANDOM() < 0.06 THEN
    v_pick := v_max_order - FLOOR(RANDOM() * v_recent)::BIGINT;
    INSERT INTO support_tickets (customer_id, order_id, category, priority, channel)
    SELECT customer_id, order_id,
           CASE WHEN status IN ('paid', 'shipped') THEN 'delivery' WHEN status = 'cancelled' THEN 'payment'
                ELSE (ARRAY['product', 'product', 'delivery', 'returns', 'other'])[1 + FLOOR(RANDOM() * 5)::INT] END,
           (ARRAY['low', 'normal', 'normal', 'normal', 'high'])[1 + FLOOR(RANDOM() * 5)::INT],
           (ARRAY['email', 'email', 'chat', 'phone'])[1 + FLOOR(RANDOM() * 4)::INT]
    FROM orders WHERE order_id = v_pick;
    IF FOUND THEN v_extra := v_extra || ', 1 ticket opened'; END IF;
  END IF;
  -- An agent answers the ticket that has waited longest, and one that was
  -- answered earlier is resolved. Fewer than half the customers rate the help.
  IF RANDOM() < 0.07 THEN
    UPDATE support_tickets
    SET first_response_at = NOW(), status = CASE WHEN RANDOM() < 0.4 THEN 'pending' ELSE 'open' END
    WHERE ticket_id = (SELECT ticket_id FROM support_tickets
                       WHERE status = 'open' AND first_response_at IS NULL ORDER BY ticket_id LIMIT 1);
  END IF;
  IF RANDOM() < 0.07 THEN
    UPDATE support_tickets
    SET status = 'resolved', resolved_at = NOW(),
        satisfaction_score = CASE WHEN RANDOM() < 0.45 THEN (ARRAY[1, 2, 3, 4, 4, 5, 5, 5])[1 + FLOOR(RANDOM() * 8)::INT] END
    WHERE ticket_id = (SELECT ticket_id FROM support_tickets
                       WHERE status IN ('open', 'pending') AND first_response_at IS NOT NULL ORDER BY ticket_id LIMIT 1);
    IF FOUND THEN v_extra := v_extra || ', 1 ticket resolved'; END IF;
  END IF;

  RAISE NOTICE '% cart(s), % order(s), % paid, % shipped, % delivered%',
    n_carts, n_orders, n_paid, n_shipped, n_delivered, v_extra;
END $$;
