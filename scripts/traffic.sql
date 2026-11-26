-- One round of simulated shop activity. The traffic service runs it in a loop
-- to stand in for the application that writes to the production database.
--
-- A round touches every kind of change the pipelines handle:
--   inserts       new orders with their lines, payments, customers, products
--   updates       order status moving along, refunds, customer and price edits
--   hard deletes  abandoned orders, together with their lines (CDC tables)
--   soft deletes  customers and products being deactivated (batch tables)
DO $$
DECLARE
  v_order      bigint;
  v_total      numeric;
  v_new_orders int := 1 + floor(random() * 3)::int;
  v_paid       int := 0;
  v_moved      int := 0;
  v_count      int;
  v_extra      text := '';
BEGIN
  -- New orders, each with one to three lines.
  FOR n IN 1..v_new_orders LOOP
    INSERT INTO orders (customer_id, status)
    SELECT customer_id, 'pending' FROM customers WHERE is_active ORDER BY random() LIMIT 1
    RETURNING order_id INTO v_order;

    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    SELECT v_order, product_id, 1 + floor(random() * 3)::int, unit_price
    FROM products WHERE is_active ORDER BY random() LIMIT 1 + floor(random() * 3)::int;

    UPDATE orders
    SET total_amount = (SELECT sum(quantity * unit_price) FROM order_items WHERE order_id = v_order)
    WHERE order_id = v_order;
  END LOOP;

  -- Some pending orders get paid.
  FOR v_order, v_total IN
    SELECT order_id, total_amount FROM orders WHERE status = 'pending' ORDER BY random() LIMIT 2
  LOOP
    UPDATE orders SET status = 'paid' WHERE order_id = v_order;
    INSERT INTO payments (order_id, method, amount, status, paid_at)
    VALUES (v_order, (ARRAY['card', 'bank_transfer', 'wallet'])[1 + floor(random() * 3)::int], v_total, 'captured', now());
    v_paid := v_paid + 1;
  END LOOP;

  -- Orders move along: shipped ones are delivered, paid ones are shipped.
  UPDATE orders SET status = 'delivered'
  WHERE order_id IN (SELECT order_id FROM orders WHERE status = 'shipped' ORDER BY random() LIMIT 2);
  GET DIAGNOSTICS v_count = ROW_COUNT; v_moved := v_moved + v_count;
  UPDATE orders SET status = 'shipped'
  WHERE order_id IN (SELECT order_id FROM orders WHERE status = 'paid' ORDER BY random() LIMIT 2);
  GET DIAGNOSTICS v_count = ROW_COUNT; v_moved := v_moved + v_count;

  -- Now and then: a paid order is cancelled and refunded.
  IF random() < 0.25 THEN
    SELECT order_id INTO v_order FROM orders WHERE status = 'paid' ORDER BY random() LIMIT 1;
    IF FOUND THEN
      UPDATE orders SET status = 'cancelled' WHERE order_id = v_order;
      UPDATE payments SET status = 'refunded' WHERE order_id = v_order;
      v_extra := v_extra || ', 1 order cancelled';
    END IF;
  END IF;

  -- Now and then: an abandoned order is deleted outright; its lines go with it.
  IF random() < 0.20 THEN
    DELETE FROM orders
    WHERE order_id = (SELECT order_id FROM orders WHERE status = 'pending' ORDER BY random() LIMIT 1);
    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count > 0 THEN v_extra := v_extra || ', 1 order deleted'; END IF;
  END IF;

  -- Now and then: a new customer signs up.
  IF random() < 0.25 THEN
    INSERT INTO customers (email, full_name, country_code, segment)
    SELECT
      'signup' || (extract(epoch FROM clock_timestamp()) * 1000)::bigint || '@example.com',
      (ARRAY['Alex','Sam','Jordan','Taylor','Morgan','Casey','Riley','Jamie','Avery','Quinn'])[1 + floor(random() * 10)::int]
        || ' ' ||
      (ARRAY['Nguyen','Tran','Le','Pham','Smith','Garcia','Kim','Tanaka','Muller','Rossi'])[1 + floor(random() * 10)::int],
      (SELECT country_code FROM countries ORDER BY random() LIMIT 1),
      CASE WHEN random() < 0.2 THEN 'business' ELSE 'consumer' END;
    v_extra := v_extra || ', 1 customer added';
  END IF;

  -- Now and then: a customer's details change, or an account is closed.
  IF random() < 0.25 THEN
    UPDATE customers SET segment = CASE segment WHEN 'consumer' THEN 'business' ELSE 'consumer' END
    WHERE customer_id = (SELECT customer_id FROM customers WHERE is_active ORDER BY random() LIMIT 1);
    v_extra := v_extra || ', 1 customer updated';
  END IF;
  IF random() < 0.03 THEN
    UPDATE customers SET is_active = false
    WHERE customer_id = (SELECT customer_id FROM customers WHERE is_active ORDER BY random() LIMIT 1);
    v_extra := v_extra || ', 1 customer deactivated';
  END IF;

  -- Now and then: the catalogue changes.
  IF random() < 0.15 THEN
    UPDATE products SET unit_price = round((unit_price * (0.9 + random() * 0.2))::numeric, 2)
    WHERE product_id = (SELECT product_id FROM products WHERE is_active ORDER BY random() LIMIT 1);
    v_extra := v_extra || ', 1 price changed';
  END IF;
  IF random() < 0.05 THEN
    INSERT INTO products (sku, name, category, unit_price)
    SELECT 'SKU-N' || (extract(epoch FROM clock_timestamp()) * 1000)::bigint, c || ' new item', c, round((5 + random() * 495)::numeric, 2)
    FROM (SELECT (ARRAY['Electronics','Home','Fashion','Books','Sports','Beauty'])[1 + floor(random() * 6)::int] AS c) AS pick;
    v_extra := v_extra || ', 1 product added';
  END IF;
  IF random() < 0.02 THEN
    UPDATE products SET is_active = false
    WHERE product_id = (SELECT product_id FROM products WHERE is_active ORDER BY random() LIMIT 1);
    v_extra := v_extra || ', 1 product retired';
  END IF;

  RAISE NOTICE '% new order(s), % paid, % moved along%', v_new_orders, v_paid, v_moved, v_extra;
END $$;
