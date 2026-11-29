-- One round of simulated marketplace activity. The traffic service runs it in
-- a loop, as the application account, to stand in for the application that
-- writes to the production database.
--
-- A round is what happens in about fifteen seconds. Two things happen in it:
--
--   1. Orders that are already there move on, each on its own clock. Whether
--      a buyer pays, how long a seller takes to ship, how long the parcel is
--      on the road and what becomes of it all follow from the order's id, so a
--      round only has to ask which steps are due by now. After a gap (the
--      service was stopped, the laptop slept) many are due at once; a round
--      takes a limited number of each kind, oldest first, and so works the
--      backlog off over the next rounds.
--   2. New things happen, as many as the size of the database calls for
--      (the marketplace.seed_scale setting): ad clicks, carts, checkouts, and
--      now and then a review, a chat, a new user, a price change and so on.
--
-- Every rule that postgres/prod/checks.sql checks is kept: order totals, one
-- order per shop in a checkout, the status history, payments, parcels and
-- their scans, settlements, the wallet, ad credit, coin and stock ledgers,
-- the counters on shops and vouchers, today's rows of the daily tables.
--
-- Everything a round writes is stamped with the moment the round began. The
-- updated_at triggers use the same moment, and batch ingestion follows these
-- columns, so no row may be dated earlier. Where one event has to come before
-- another in the same round (a label before the pickup, a click before the
-- order it led to), the first is stamped a millisecond earlier.
--
-- Rows are picked by id or through small indexed lookups, never by sorting a
-- large table, so a round stays quick at full size. The round is one
-- transaction: if anything fails, nothing of it is kept.
DO $$
DECLARE
  v_now CONSTANT TIMESTAMPTZ := NOW();
  v_before CONSTANT TIMESTAMPTZ := NOW() - INTERVAL '1 millisecond';
  v_scale NUMERIC := COALESCE(NULLIF(CURRENT_SETTING('marketplace.seed_scale', TRUE), ''), '1')::NUMERIC;
  v_rate FLOAT8; -- how busy this round is: the scale times the time of day and the day's sale
  v_cap INT; -- most steps of one kind a round takes from the backlog

  -- The markets, and what differs between them. confirm: days after delivery
  -- before an order completes by itself. cod: share of checkouts paid on
  -- delivery. refused: share of those parcels the buyer refuses. coin: value
  -- of a loyalty coin. ship: a standard parcel's delivery charge. unit: the
  -- smallest round amount of money.
  c_markets CONSTANT TEXT[] := ARRAY['ID', 'VN', 'TH', 'PH', 'MY', 'SG'];
  c_confirm CONSTANT INT[] := ARRAY[2, 3, 3, 3, 4, 4];
  c_cod CONSTANT FLOAT8[] := ARRAY[0.35, 0.55, 0.40, 0.60, 0.20, 0.03];
  c_refused CONSTANT FLOAT8[] := ARRAY[0.075, 0.085, 0.065, 0.095, 0.060, 0.060];
  c_coin CONSTANT NUMERIC[] := ARRAY[160, 250, 0.3509, 0.5814, 0.0444, 0.0134];
  c_ship CONSTANT NUMERIC[] := ARRAY[12000, 21000, 39, 70, 5.8, 2.1];
  c_unit CONSTANT NUMERIC[] := ARRAY[500, 1000, 1, 1, 0.1, 0.1];

  -- Orders to cancel and to complete, collected while the round looks at
  -- payments, parcels and returns, and dealt with in one place each.
  q_cancel BIGINT[] := '{}';
  q_cancel_reason TEXT[] := '{}';
  q_cancel_by TEXT[] := '{}';
  q_complete BIGINT[] := '{}';
  -- Ad clicks to record: the ad, the user, and the order line a click led to.
  q_click_ad BIGINT[] := '{}';
  q_click_user BIGINT[] := '{}';
  q_click_item BIGINT[] := '{}';
  q_click_order BIGINT[] := '{}';
  -- The lines of the checkout being built.
  l_variant BIGINT[]; l_product BIGINT[]; l_shop BIGINT[]; l_quantity INT[]; l_price NUMERIC[]; l_original NUMERIC[];
  l_source TEXT[]; l_campaign BIGINT[]; l_days INT[]; l_weight INT[]; l_centre BIGINT[];

  r RECORD;
  v_o orders%ROWTYPE;
  v_shop shops%ROWTYPE;
  v_user users%ROWTYPE;
  m INT; -- position of the market in c_markets
  i INT; j INT; n INT;
  h1 FLOAT8; h2 FLOAT8; h3 FLOAT8; h4 FLOAT8;
  v_id BIGINT; v_id2 BIGINT; v_shipment BIGINT; v_payment BIGINT; v_checkout BIGINT; v_order BIGINT; v_item BIGINT; v_cart BIGINT;
  v_product BIGINT; v_variant BIGINT; v_campaign BIGINT; v_voucher BIGINT; v_ad BIGINT; v_live BIGINT; v_affiliate BIGINT;
  v_code TEXT; v_text TEXT; v_city TEXT; v_zone TEXT; v_market TEXT; v_currency TEXT; v_source TEXT; v_status TEXT;
  v_days FLOAT8; v_due TIMESTAMPTZ; v_day DATE; v_day_start TIMESTAMPTZ;
  v_amount NUMERIC; v_items NUMERIC; v_total NUMERIC; v_fee NUMERIC; v_rate_fee NUMERIC; v_cost NUMERIC; v_balance NUMERIC; v_lot NUMERIC; v_price NUMERIC;
  v_shop_voucher NUMERIC; v_platform_voucher NUMERIC; v_shipping_discount NUMERIC; v_coin_amount NUMERIC;
  v_weighted NUMERIC; v_returned NUMERIC; v_refund NUMERIC; v_to_buyer NUMERIC; v_commission NUMERIC; v_service NUMERIC; v_transaction NUMERIC; v_escrow NUMERIC;
  v_coins INT; v_units INT; v_lines INT; v_weight INT; v_quantity INT; v_max INT;
  v_is_cod BOOLEAN; v_full BOOLEAN; v_found BOOLEAN;
  max_user BIGINT; max_product BIGINT; max_item BIGINT; max_checkout BIGINT; max_ad BIGINT; max_shop BIGINT; max_variant BIGINT;
  -- What the round did, for its one line of output.
  n_paid INT := 0; n_expired INT := 0; n_shipped INT := 0; n_scans INT := 0; n_delivered INT := 0; n_completed INT := 0; n_cancelled INT := 0;
  n_returns INT := 0; n_clicks INT := 0; n_carts INT := 0; n_checkouts INT := 0; n_orders INT := 0;
  v_extra TEXT := '';
BEGIN
  -- Evenings are busier than mornings and nights are quiet (by the clock of
  -- Bangkok, Jakarta and Hanoi); a double day brings three to five times the
  -- usual, a payday rather more than usual.
  v_rate := v_scale
    * (ARRAY[0.35, 0.2, 0.15, 0.12, 0.15, 0.3, 0.6, 0.9, 1.0, 1.05, 1.1, 1.15, 1.25, 1.2, 1.1, 1.05, 1.1, 1.2, 1.4, 1.7, 1.9, 1.8, 1.4, 0.8])
        [1 + EXTRACT(HOUR FROM v_now AT TIME ZONE 'Asia/Bangkok')::INT]
    * CASE WHEN EXTRACT(MONTH FROM v_now AT TIME ZONE 'Asia/Bangkok') = EXTRACT(DAY FROM v_now AT TIME ZONE 'Asia/Bangkok')
             THEN CASE WHEN EXTRACT(MONTH FROM v_now AT TIME ZONE 'Asia/Bangkok') >= 9 THEN 5 ELSE 3 END
           WHEN EXTRACT(DAY FROM v_now AT TIME ZONE 'Asia/Bangkok') = 15
             OR EXTRACT(MONTH FROM (v_now AT TIME ZONE 'Asia/Bangkok') + INTERVAL '3 days') <> EXTRACT(MONTH FROM v_now AT TIME ZONE 'Asia/Bangkok') THEN 1.4
           ELSE 1 END;
  v_cap := GREATEST(4, CEIL(60 * v_scale))::INT;

  SELECT MAX(user_id) INTO max_user FROM users;
  SELECT MAX(product_id) INTO max_product FROM products;
  SELECT MAX(variant_id) INTO max_variant FROM product_variants;
  SELECT MAX(order_item_id) INTO max_item FROM order_items;
  SELECT MAX(checkout_id) INTO max_checkout FROM checkouts;
  SELECT MAX(ad_id) INTO max_ad FROM ads;
  SELECT MAX(shop_id) INTO max_shop FROM shops;

  -- =================================================== orders that move on
  -- ---------------------------------------------------- prepaid payments
  -- A checkout is paid once, for all its orders: within minutes by wallet or
  -- card, within hours by bank transfer. A few are never paid, and the system
  -- cancels their orders after one to three days, depending on the method.
  FOR r IN
    SELECT c.checkout_id, c.total_amount, c.payment_method_id, c.currency_code, k.never_paid, h.h_fail
    FROM (SELECT DISTINCT checkout_id FROM orders WHERE status = 'unpaid') AS u
    JOIN checkouts AS c USING (checkout_id)
    JOIN payment_methods AS pm USING (payment_method_id)
    CROSS JOIN LATERAL (SELECT (HASHINT8(c.checkout_id * 97 + 1) & 65535) / 65536.0 AS h_paid, (HASHINT8(c.checkout_id * 97 + 2) & 65535) / 65536.0 AS h_delay,
                               (HASHINT8(c.checkout_id * 97 + 3) & 65535) / 65536.0 AS h_fail) AS h
    CROSS JOIN LATERAL (
      SELECT h.h_paid < CASE WHEN pm.method_type = 'bank_transfer' THEN 0.045 ELSE 0.016 END AS never_paid,
             c.created_at + INTERVAL '1 second' * CASE WHEN pm.method_type = 'bank_transfer' THEN 120 + 21600 * POWER(h.h_delay, 3) ELSE 15 + 480 * h.h_delay * h.h_delay END AS pays_at,
             -- Ten minutes inside the three days, so that the cancellation never falls after them.
             c.created_at + INTERVAL '1 hour' * 24 * (1 + c.payment_method_id % 3) - CASE WHEN c.payment_method_id % 3 = 2 THEN INTERVAL '10 minutes' ELSE INTERVAL '0' END AS expires_at
    ) AS k
    WHERE (NOT k.never_paid AND k.pays_at <= v_now) OR (k.never_paid AND k.expires_at <= v_now)
    ORDER BY c.checkout_id LIMIT v_cap
  LOOP
    -- A payment request left open by an earlier attempt lapses either way.
    UPDATE payments SET status = 'expired' WHERE checkout_id = r.checkout_id AND status = 'pending';
    v_found := FOUND;
    IF r.never_paid THEN
      IF NOT v_found THEN
        INSERT INTO payments (checkout_id, payment_method_id, currency_code, amount, status, created_at, updated_at)
        VALUES (r.checkout_id, r.payment_method_id, r.currency_code, r.total_amount, 'expired', v_now, v_now);
      END IF;
      FOR v_id IN SELECT order_id FROM orders WHERE checkout_id = r.checkout_id AND status = 'unpaid' LOOP
        q_cancel := q_cancel || v_id; q_cancel_reason := q_cancel_reason || 'payment_timeout'; q_cancel_by := q_cancel_by || 'system';
      END LOOP;
      n_expired := n_expired + 1;
    ELSE
      -- One payment in twelve needs a second try.
      IF r.h_fail < 0.085 THEN
        INSERT INTO payments (checkout_id, payment_method_id, currency_code, amount, status, failure_reason, created_at, updated_at)
        VALUES (r.checkout_id, r.payment_method_id, r.currency_code, r.total_amount, 'failed',
                (ARRAY['insufficient_funds', 'bank_declined', 'authentication_failed', 'timeout'])[1 + FLOOR(r.h_fail * 47)::INT % 4], v_before, v_before);
      END IF;
      INSERT INTO payments (checkout_id, payment_method_id, currency_code, amount, status, provider_reference, created_at, updated_at)
      VALUES (r.checkout_id, r.payment_method_id, r.currency_code, r.total_amount, 'succeeded', 'PAY-' || UPPER(SUBSTR(MD5(r.checkout_id::TEXT || v_now::TEXT), 1, 14)), v_now, v_now);
      -- The seller's deadline runs from payment, by the slowest product of the order.
      UPDATE orders AS o
      SET status = 'to_ship', paid_at = v_now,
          ship_by_at = v_now + INTERVAL '1 hour' * 24 * (SELECT MAX(p.days_to_ship) FROM order_items AS i JOIN products AS p USING (product_id) WHERE i.order_id = o.order_id)
      WHERE o.checkout_id = r.checkout_id AND o.status = 'unpaid';
      INSERT INTO order_status_history (order_id, from_status, to_status, changed_at)
      SELECT order_id, 'unpaid', 'to_ship', v_now FROM orders WHERE checkout_id = r.checkout_id AND paid_at = v_now;
      UPDATE checkouts SET updated_at = v_now WHERE checkout_id = r.checkout_id;
      n_paid := n_paid + 1;
    END IF;
  END LOOP;

  -- ----------------------------------------------------- sellers ship
  -- A fulfilment centre ships within a day. A seller usually ships within the
  -- days the listing promises; some shops are late more often than others.
  -- Before shipping, about 1% of orders are cancelled by the buyer, 0.7% by
  -- the seller for lack of stock, and 0.2% are never shipped and cancelled by
  -- the system a day or two after the deadline.
  FOR r IN
    SELECT o.order_id, k.act
    FROM orders AS o
    JOIN shops AS s USING (shop_id)
    CROSS JOIN LATERAL (
      SELECT COALESCE(CASE WHEN NOT o.is_cod THEN o.paid_at END, o.ordered_at) AS start_at,
             (HASHINT8(o.order_id * 97 + 1) & 65535) / 65536.0 AS h_cancel, (HASHINT8(o.order_id * 97 + 2) & 65535) / 65536.0 AS h_time,
             (HASHINT8(o.order_id * 97 + 3) & 65535) / 65536.0 AS h_late, (HASHINT8(o.order_id * 97 + 4) & 65535) / 65536.0 AS h_when,
             (HASHINT8(o.shop_id * 97 + 5) & 65535) / 65536.0 AS h_shop
    ) AS h
    CROSS JOIN LATERAL (
      SELECT CASE WHEN h.h_cancel < CASE WHEN o.is_cod THEN 0.013 ELSE 0.010 END THEN 'buyer' WHEN h.h_cancel < 0.020 THEN 'seller'
                  WHEN h.h_cancel < 0.022 THEN 'never' ELSE 'ship' END AS act,
             CASE WHEN s.fulfilment_type = 'platform' THEN INTERVAL '1 hour' * 24 * (0.2 + 0.75 * h.h_time)
                  WHEN h.h_late < CASE s.shop_type WHEN 'mall' THEN 0.025 WHEN 'preferred' THEN 0.045 ELSE 0.03 + 0.14 * h.h_shop END THEN (o.ship_by_at - h.start_at) * (1.04 + 1.2 * h.h_time)
                  ELSE (o.ship_by_at - h.start_at) * (0.15 + 0.8 * POWER(h.h_time, 1.3)) END AS handling
    ) AS k
    WHERE o.status = 'to_ship'
      AND v_now >= CASE k.act WHEN 'buyer' THEN h.start_at + k.handling * 0.9 * h.h_when WHEN 'seller' THEN h.start_at + k.handling * (0.3 + 0.6 * h.h_when)
                              WHEN 'never' THEN o.ship_by_at + INTERVAL '1 hour' * 24 * (1 + h.h_when) ELSE h.start_at + k.handling END
    ORDER BY o.order_id LIMIT v_cap
  LOOP
    IF r.act <> 'ship' THEN
      q_cancel := q_cancel || r.order_id; q_cancel_by := q_cancel_by || CASE r.act WHEN 'buyer' THEN 'buyer' WHEN 'seller' THEN 'seller' ELSE 'system' END;
      q_cancel_reason := q_cancel_reason || CASE r.act WHEN 'seller' THEN 'out_of_stock' WHEN 'never' THEN 'not_shipped'
        ELSE (ARRAY['changed_mind', 'changed_mind', 'found_cheaper_elsewhere', 'wrong_address', 'ordered_by_mistake'])[1 + (r.order_id % 5)::INT] END;
      CONTINUE;
    END IF;
    SELECT * INTO v_o FROM orders WHERE order_id = r.order_id;
    -- The parcel leaves from where the stock is: a fulfilment centre, or the seller.
    SELECT l.fulfilment_centre_id INTO v_id FROM order_items AS i JOIN inventory_levels AS l USING (variant_id) WHERE i.order_id = r.order_id LIMIT 1;
    SELECT SUM(p.weight_grams * i.quantity) INTO v_weight FROM order_items AS i JOIN products AS p USING (product_id) WHERE i.order_id = r.order_id;
    SELECT COALESCE(fc.city, a.city) INTO v_city
    FROM shops AS s LEFT JOIN user_addresses AS a ON a.user_id = s.owner_user_id AND a.is_default LEFT JOIN fulfilment_centres AS fc ON fc.fulfilment_centre_id = v_id
    WHERE s.shop_id = v_o.shop_id LIMIT 1;
    INSERT INTO shipments (order_id, logistics_channel_id, tracking_number, status, handover_method, fulfilment_centre_id, weight_grams, shipping_cost, cod_amount,
                           delivery_attempts, created_at, picked_up_at, updated_at)
    VALUES (r.order_id, v_o.logistics_channel_id, v_o.market_code || LPAD(v_o.logistics_channel_id::TEXT, 2, '0') || LPAD(r.order_id::TEXT, 10, '0'), 'in_transit',
            CASE WHEN v_id IS NOT NULL THEN 'fulfilment_centre' WHEN r.order_id % 3 = 0 THEN 'drop_off' ELSE 'pickup' END, v_id, v_weight, v_o.shipping_fee,
            CASE WHEN v_o.is_cod THEN v_o.total_amount END, 0, v_before, v_now, v_now)
    RETURNING shipment_id INTO v_shipment;
    INSERT INTO shipment_tracking_events (shipment_id, event_code, location_city, event_at)
    VALUES (v_shipment, 'label_created', v_city, v_before), (v_shipment, 'picked_up', v_city, v_now);
    UPDATE orders SET status = 'shipped', shipped_at = v_now WHERE order_id = r.order_id;
    INSERT INTO order_status_history (order_id, from_status, to_status, changed_at) VALUES (r.order_id, 'to_ship', 'shipped', v_now);
    -- A third of late shipments cost the shop a penalty point.
    IF v_now > v_o.ship_by_at AND r.order_id % 3 = 0 THEN
      INSERT INTO shop_penalty_points (shop_id, violation_type, points, order_id, quarter, issued_at)
      SELECT v_o.shop_id, 'late_shipment', 1, r.order_id, TO_CHAR(v_now AT TIME ZONE k.timezone, 'YYYY"-Q"Q'), v_now FROM markets AS k WHERE k.market_code = v_o.market_code;
    END IF;
    n_shipped := n_shipped + 1;
  END LOOP;

  -- ------------------------------------------------------ parcels move
  -- Each parcel has its time on the road, from the service's promise. Most
  -- are scanned again only when the courier loads them for delivery; some
  -- pass a hub first. A delivery attempt can fail and is repeated the next
  -- day; a refused cash-on-delivery parcel travels back to the seller, and
  -- the order is cancelled. One parcel in 800 is lost.
  n := 0;
  FOR r IN
    SELECT s.shipment_id, s.order_id, s.status, s.picked_up_at, s.updated_at, s.delivery_attempts, o.status AS order_status, o.is_cod, o.market_code,
           o.total_amount, o.checkout_id, o.payment_method_id, o.currency_code, o.shipping_address_id, lc.service_level, lc.min_days, lc.max_days
    FROM shipments AS s
    JOIN orders AS o USING (order_id)
    JOIN logistics_channels AS lc ON lc.logistics_channel_id = s.logistics_channel_id
    WHERE s.status IN ('in_transit', 'out_for_delivery', 'delivery_failed', 'returning') AND s.updated_at <= v_now - INTERVAL '45 minutes'
    ORDER BY s.shipment_id
  LOOP
    EXIT WHEN n >= 2 * v_cap;
    m := ARRAY_POSITION(c_markets, r.market_code);
    h1 := (HASHINT8(r.order_id * 97 + 11) & 65535) / 65536.0; h2 := (HASHINT8(r.order_id * 97 + 12) & 65535) / 65536.0;
    h3 := (HASHINT8(r.order_id * 97 + 13) & 65535) / 65536.0; h4 := (HASHINT8(r.order_id * 97 + 14) & 65535) / 65536.0;
    v_days := CASE WHEN r.service_level = 'same_day' THEN 0.12 + 0.6 * h1
                   ELSE r.min_days + 0.4 + (r.max_days - r.min_days) * POWER(h1, 1.6) + CASE WHEN h2 < 0.06 THEN 1 + 3 * h1 ELSE 0 END END;
    v_code := NULL;
    IF r.status = 'in_transit' THEN
      IF r.updated_at = r.picked_up_at THEN v_text := 'picked_up';
      ELSE SELECT event_code INTO v_text FROM shipment_tracking_events WHERE shipment_id = r.shipment_id ORDER BY tracking_event_id DESC LIMIT 1;
      END IF;
      IF v_text = 'departed_hub' THEN
        IF v_now >= r.picked_up_at + INTERVAL '1 hour' * 24 * v_days * 0.8 THEN v_code := 'arrived_at_hub'; END IF;
      ELSIF h3 < 0.00125 THEN
        IF v_now >= r.picked_up_at + INTERVAL '1 hour' * 24 * (v_days + 5 + 5 * h4) THEN v_code := 'lost'; END IF;
      ELSIF v_text = 'picked_up' AND (r.service_level = 'cross_border' OR h4 < 0.07) THEN
        IF v_now >= r.picked_up_at + INTERVAL '1 hour' * 24 * v_days * 0.4 THEN v_code := 'arrived_at_hub'; END IF;
      ELSIF v_now >= GREATEST(r.picked_up_at + INTERVAL '1 hour' * 24 * v_days * 0.85, r.updated_at + INTERVAL '1 hour') THEN
        v_code := 'out_for_delivery';
      END IF;
    ELSIF r.status = 'out_for_delivery' THEN
      IF v_now >= r.updated_at + INTERVAL '1 hour' * (1 + 5 * h4) THEN
        -- h3 decides: refused for good, a first attempt that fails, or delivered.
        h2 := CASE WHEN r.is_cod THEN c_refused[m] ELSE 0.0033 END + 0.00125;
        v_code := CASE WHEN h3 < h2 OR (h3 < h2 + 0.025 AND r.delivery_attempts = 1) THEN 'delivery_attempt_failed' ELSE 'delivered' END;
        -- A refused parcel is offered once more four times in ten; after that, or after a second refusal, it goes back.
        IF h3 < h2 AND (r.delivery_attempts >= 2 OR h1 >= 0.4) THEN
          q_cancel := q_cancel || r.order_id; q_cancel_reason := q_cancel_reason || 'delivery_failed'; q_cancel_by := q_cancel_by || 'system';
        END IF;
      END IF;
    ELSIF r.status = 'delivery_failed' THEN
      IF r.order_status = 'shipped' AND v_now >= r.updated_at + INTERVAL '1 hour' * (19 + 12 * h4) THEN v_code := 'out_for_delivery';
      ELSIF r.order_status = 'cancelled' AND v_now >= r.updated_at + INTERVAL '1 hour' * (12 + 24 * h4) THEN v_code := 'returning_to_sender';
      END IF;
    ELSIF v_now >= r.updated_at + INTERVAL '1 hour' * 24 * v_days * (0.6 + 0.4 * h4) THEN
      v_code := 'returned_to_sender';
    END IF;
    CONTINUE WHEN v_code IS NULL;

    SELECT city INTO v_city FROM user_addresses WHERE address_id = r.shipping_address_id;
    INSERT INTO shipment_tracking_events (shipment_id, event_code, location_city, event_at)
    VALUES (r.shipment_id, v_code, CASE WHEN v_code = 'lost' THEN NULL ELSE v_city END, v_now);
    UPDATE shipments
    SET status = CASE v_code WHEN 'arrived_at_hub' THEN 'in_transit' WHEN 'delivery_attempt_failed' THEN 'delivery_failed' WHEN 'returning_to_sender' THEN 'returning' ELSE v_code END,
        delivery_attempts = delivery_attempts + (v_code = 'out_for_delivery')::INT,
        delivered_at = CASE WHEN v_code = 'delivered' THEN v_now END
    WHERE shipment_id = r.shipment_id;
    n := n + 1; n_scans := n_scans + 1;

    IF v_code = 'delivered' THEN
      -- Cash on delivery is paid now, to the courier: one payment for this order.
      UPDATE orders SET status = 'delivered', delivered_at = v_now, paid_at = CASE WHEN is_cod THEN v_now ELSE paid_at END WHERE order_id = r.order_id;
      INSERT INTO order_status_history (order_id, from_status, to_status, changed_at) VALUES (r.order_id, 'shipped', 'delivered', v_now);
      IF r.is_cod THEN
        INSERT INTO payments (checkout_id, order_id, payment_method_id, currency_code, amount, status, provider_reference, created_at, updated_at)
        VALUES (r.checkout_id, r.order_id, r.payment_method_id, r.currency_code, r.total_amount, 'succeeded', 'COD-' || UPPER(SUBSTR(MD5(r.order_id::TEXT || v_now::TEXT), 1, 14)), v_now, v_now);
      END IF;
      n_delivered := n_delivered + 1;
    ELSIF v_code = 'lost' THEN
      q_cancel := q_cancel || r.order_id; q_cancel_reason := q_cancel_reason || 'parcel_lost'; q_cancel_by := q_cancel_by || 'system';
    ELSIF v_code = 'returned_to_sender' THEN
      -- The goods are back on the seller's shelf.
      INSERT INTO inventory_movements (variant_id, fulfilment_centre_id, movement_type, quantity, order_item_id, created_at)
      SELECT i.variant_id, l.fulfilment_centre_id, 'cancellation', i.quantity, i.order_item_id, v_now
      FROM order_items AS i JOIN inventory_levels AS l USING (variant_id) WHERE i.order_id = r.order_id;
      UPDATE inventory_levels AS l SET quantity_on_hand = l.quantity_on_hand + i.quantity, updated_at = v_now
      FROM (SELECT variant_id, SUM(quantity) AS quantity FROM order_items WHERE order_id = r.order_id GROUP BY variant_id) AS i WHERE l.variant_id = i.variant_id;
    END IF;
  END LOOP;

  -- ------------------------------------------- delivered: return or complete
  -- About 3% of delivered orders get a return request, within the days the
  -- buyer has to confirm receipt. The others complete when the buyer confirms
  -- (six in ten do) or when those days are over. An order with a request
  -- waits until the request is settled.
  n := 0;
  FOR r IN
    SELECT o.order_id, o.user_id, o.delivered_at, o.market_code, s.is_cross_border, rt.return_id, rt.status AS return_status, rt.resolved_at
    FROM orders AS o
    JOIN shops AS s USING (shop_id)
    LEFT JOIN returns AS rt ON rt.order_id = o.order_id
    WHERE o.status = 'delivered' AND o.delivered_at <= v_now - INTERVAL '20 minutes'
    ORDER BY o.order_id
  LOOP
    EXIT WHEN n >= v_cap;
    v_max := c_confirm[ARRAY_POSITION(c_markets, r.market_code)];
    h1 := (HASHINT8(r.order_id * 97 + 21) & 65535) / 65536.0; h2 := (HASHINT8(r.order_id * 97 + 22) & 65535) / 65536.0;
    h3 := (HASHINT8(r.order_id * 97 + 23) & 65535) / 65536.0; h4 := (HASHINT8(r.order_id * 97 + 24) & 65535) / 65536.0;
    IF r.return_id IS NOT NULL THEN
      -- Settled without everything being refunded (that would have cancelled the order): it completes some hours later.
      IF r.return_status IN ('refunded', 'rejected', 'cancelled') AND v_now >= r.resolved_at + INTERVAL '1 hour' * (0.1 + 11 * h2) THEN
        q_complete := q_complete || r.order_id; n := n + 1;
      END IF;
    ELSIF h1 < CASE WHEN r.is_cross_border THEN 0.045 ELSE 0.029 END THEN
      CONTINUE WHEN v_now < r.delivered_at + INTERVAL '1 hour' * 24 * v_max * (0.02 + 0.93 * h2);
      SELECT COUNT(*), SUM(quantity), MIN(order_item_id) INTO v_lines, v_units, v_item FROM order_items WHERE order_id = r.order_id;
      -- Everything goes back when the order was a single unit, and six times in ten otherwise.
      v_full := v_units = 1 OR h3 < 0.6;
      INSERT INTO returns (order_id, user_id, return_type, reason, status, requested_at, updated_at)
      VALUES (r.order_id, r.user_id, CASE WHEN h4 < 0.4 THEN 'refund_only' ELSE 'return_and_refund' END,
              (ARRAY['damaged', 'damaged', 'not_as_described', 'not_as_described', 'not_as_described', 'wrong_item', 'wrong_item', 'missing_parts', 'counterfeit', 'changed_mind', 'not_received'])
                [1 + FLOOR(h3 * 997)::INT % CASE WHEN h4 < 0.4 THEN 11 ELSE 10 END], 'requested', v_now, v_now)
      RETURNING return_id INTO v_id;
      -- Otherwise part of it: the first line of several, or all but one unit of a single line.
      INSERT INTO return_items (return_id, order_item_id, quantity, created_at)
      SELECT v_id, i.order_item_id, CASE WHEN v_full OR v_lines > 1 THEN i.quantity ELSE i.quantity - 1 END, v_now
      FROM order_items AS i WHERE i.order_id = r.order_id AND (v_full OR i.order_item_id = v_item);
      n := n + 1; n_returns := n_returns + 1;
    ELSIF v_now >= r.delivered_at + INTERVAL '1 hour' * 24 * v_max * CASE WHEN h3 < 0.6 THEN 0.98 * POWER(h4, 1.5) ELSE 1 END THEN
      q_complete := q_complete || r.order_id; n := n + 1;
    END IF;
  END LOOP;

  -- ------------------------------------------------------ returns move on
  -- The seller answers within three days: accepts, or disputes (one in five),
  -- which passes the case to the platform; a few buyers withdraw. A refund
  -- without goods is paid within a day; goods take three to eight days to come
  -- back; the platform decides a dispute in two to six days, for the buyer
  -- rather more often than not.
  n := 0;
  FOR r IN
    SELECT rt.return_id, rt.order_id, rt.status, rt.return_type, rt.requested_at, rt.updated_at, o.total_amount, o.items_amount, o.shop_voucher_amount,
           o.platform_voucher_amount, o.coins_redeemed_amount, o.is_cod, o.checkout_id
    FROM returns AS rt JOIN orders AS o USING (order_id)
    WHERE rt.status IN ('requested', 'accepted', 'disputed') AND rt.updated_at <= v_now - INTERVAL '2 hours'
    ORDER BY rt.return_id
  LOOP
    EXIT WHEN n >= v_cap;
    h1 := (HASHINT8(r.return_id * 97 + 31) & 65535) / 65536.0; h2 := (HASHINT8(r.return_id * 97 + 32) & 65535) / 65536.0;
    h3 := (HASHINT8(r.return_id * 97 + 33) & 65535) / 65536.0;
    v_status := NULL;
    IF r.status = 'requested' THEN
      IF v_now >= r.requested_at + INTERVAL '1 hour' * 24 * (0.3 + 2.7 * h1) THEN
        v_status := CASE WHEN h2 < 0.20 THEN 'disputed' WHEN h2 < 0.28 THEN 'cancelled' ELSE 'accepted' END;
      END IF;
    ELSIF r.status = 'accepted' THEN
      IF v_now >= r.updated_at + INTERVAL '1 hour' * 24 * CASE WHEN r.return_type = 'refund_only' THEN 0.1 + 0.9 * h3 ELSE 3 + 5 * h3 END THEN v_status := 'refunded'; END IF;
    ELSIF v_now >= r.updated_at + INTERVAL '1 hour' * 24 * (2 + 4 * h3) THEN
      v_status := CASE WHEN h1 < 0.55 THEN 'refunded' ELSE 'rejected' END;
    END IF;
    CONTINUE WHEN v_status IS NULL;
    n := n + 1; n_returns := n_returns + 1;
    IF v_status <> 'refunded' THEN
      UPDATE returns
      SET status = v_status, is_disputed = is_disputed OR v_status = 'disputed', resolved_at = CASE WHEN v_status IN ('rejected', 'cancelled') THEN v_now END
      WHERE return_id = r.return_id;
      CONTINUE;
    END IF;
    -- The buyer gets back what they paid for the returned goods, or everything when the whole order goes back.
    SELECT SUM(ri.quantity * i.unit_price), SUM(ri.quantity) = (SELECT SUM(quantity) FROM order_items WHERE order_id = r.order_id)
    INTO v_returned, v_full
    FROM return_items AS ri JOIN order_items AS i USING (order_item_id) WHERE ri.return_id = r.return_id;
    v_refund := CASE WHEN v_full THEN r.total_amount
                     ELSE GREATEST(0.01, ROUND(v_returned * (r.items_amount - r.shop_voucher_amount - r.platform_voucher_amount - r.coins_redeemed_amount) / r.items_amount, 2)) END;
    UPDATE returns SET status = 'refunded', resolved_at = v_now, refund_amount = v_refund WHERE return_id = r.return_id;
    SELECT payment_id INTO v_payment FROM payments
    WHERE checkout_id = r.checkout_id AND status = 'succeeded' AND order_id IS NOT DISTINCT FROM CASE WHEN r.is_cod THEN r.order_id END;
    INSERT INTO refunds (order_id, payment_id, return_id, amount, reason, status, created_at, updated_at)
    VALUES (r.order_id, v_payment, r.return_id, v_refund, 'return', 'pending', v_now, v_now);
    -- Goods that were sent back go on the shelf again.
    IF r.return_type = 'return_and_refund' THEN
      INSERT INTO inventory_movements (variant_id, fulfilment_centre_id, movement_type, quantity, order_item_id, created_at)
      SELECT i.variant_id, l.fulfilment_centre_id, 'return', ri.quantity, i.order_item_id, v_now
      FROM return_items AS ri JOIN order_items AS i USING (order_item_id) JOIN inventory_levels AS l USING (variant_id) WHERE ri.return_id = r.return_id;
      UPDATE inventory_levels AS l SET quantity_on_hand = l.quantity_on_hand + x.quantity, updated_at = v_now
      FROM (SELECT i.variant_id, SUM(ri.quantity) AS quantity FROM return_items AS ri JOIN order_items AS i USING (order_item_id) WHERE ri.return_id = r.return_id GROUP BY i.variant_id) AS x
      WHERE l.variant_id = x.variant_id;
    END IF;
    -- An order refunded in full ends cancelled, and is never settled with the seller.
    IF v_full THEN
      q_cancel := q_cancel || r.order_id; q_cancel_reason := q_cancel_reason || 'returned'; q_cancel_by := q_cancel_by || 'system';
    END IF;
  END LOOP;

  -- ------------------------------------------------------- cancellations
  -- Whatever the reason: the status and its history; stock back if the goods
  -- never left; the money back if it was paid (a return has its own refund);
  -- coins back if any were spent; and the affiliate's commission is off. A
  -- seller who cancels, or never ships, gets penalty points.
  FOR i IN 1..COALESCE(ARRAY_LENGTH(q_cancel, 1), 0) LOOP
    SELECT * INTO v_o FROM orders WHERE order_id = q_cancel[i];
    CONTINUE WHEN v_o.status IN ('cancelled', 'completed');
    UPDATE orders SET status = 'cancelled', cancel_reason = q_cancel_reason[i], cancelled_by = q_cancel_by[i], cancelled_at = v_now WHERE order_id = v_o.order_id;
    INSERT INTO order_status_history (order_id, from_status, to_status, changed_at) VALUES (v_o.order_id, v_o.status, 'cancelled', v_now);
    IF v_o.shipped_at IS NULL THEN
      INSERT INTO inventory_movements (variant_id, fulfilment_centre_id, movement_type, quantity, order_item_id, created_at)
      SELECT it.variant_id, l.fulfilment_centre_id, 'cancellation', it.quantity, it.order_item_id, v_now
      FROM order_items AS it JOIN inventory_levels AS l USING (variant_id) WHERE it.order_id = v_o.order_id;
      UPDATE inventory_levels AS l SET quantity_on_hand = l.quantity_on_hand + x.quantity, updated_at = v_now
      FROM (SELECT variant_id, SUM(quantity) AS quantity FROM order_items WHERE order_id = v_o.order_id GROUP BY variant_id) AS x WHERE l.variant_id = x.variant_id;
    END IF;
    IF v_o.paid_at IS NOT NULL AND q_cancel_reason[i] <> 'returned' THEN
      INSERT INTO refunds (order_id, payment_id, amount, reason, status, created_at, updated_at)
      SELECT v_o.order_id, p.payment_id, v_o.total_amount, 'cancellation', 'pending', v_now, v_now
      FROM payments AS p WHERE p.checkout_id = v_o.checkout_id AND p.status = 'succeeded' AND p.order_id IS NOT DISTINCT FROM CASE WHEN v_o.is_cod THEN v_o.order_id END;
    END IF;
    IF v_o.coins_redeemed_amount > 0 THEN
      SELECT -SUM(coins) INTO v_coins FROM coin_transactions WHERE user_id = v_o.user_id AND order_id = v_o.order_id AND transaction_type = 'spent_order';
      INSERT INTO coin_transactions (user_id, transaction_type, coins, order_id, created_at) VALUES (v_o.user_id, 'refunded', v_coins, v_o.order_id, v_now);
      UPDATE users SET coin_balance = coin_balance + v_coins WHERE user_id = v_o.user_id;
    END IF;
    UPDATE affiliate_conversions SET status = 'rejected' WHERE order_id = v_o.order_id;
    IF q_cancel_reason[i] IN ('out_of_stock', 'not_shipped') THEN
      INSERT INTO shop_penalty_points (shop_id, violation_type, points, order_id, quarter, issued_at)
      SELECT v_o.shop_id, 'non_fulfilment', CASE WHEN q_cancel_reason[i] = 'not_shipped' THEN 2 ELSE 1 END, v_o.order_id, TO_CHAR(v_now AT TIME ZONE k.timezone, 'YYYY"-Q"Q'), v_now
      FROM markets AS k WHERE k.market_code = v_o.market_code;
    END IF;
    n_cancelled := n_cancelled + 1;
  END LOOP;

  -- --------------------------------------------------------- completions
  -- The order completes and is settled with its shop: the goods, less the
  -- shop's own voucher and what was refunded through a return, less
  -- commission (line by line, at the rate of the day of the order for the
  -- market, the product's top-level category and the kind of shop), less the
  -- service fee of the programmes the shop is in (3% free shipping, 2%
  -- cashback) and the payment method's fee on what the buyer paid and kept.
  -- Delivery is charged to the buyer and the platform and passed on to the
  -- carrier. What is left reaches the seller's wallet, and the buyer earns
  -- coins if the shop is in the cashback programme.
  FOR i IN 1..COALESCE(ARRAY_LENGTH(q_complete, 1), 0) LOOP
    SELECT * INTO v_o FROM orders WHERE order_id = q_complete[i];
    CONTINUE WHEN v_o.status <> 'delivered';
    SELECT * INTO v_shop FROM shops WHERE shop_id = v_o.shop_id;
    m := ARRAY_POSITION(c_markets, v_o.market_code);
    SELECT SUM(cr.rate * it.unit_price * (it.quantity - COALESCE(x.quantity, 0))), SUM(it.unit_price * COALESCE(x.quantity, 0))
    INTO v_weighted, v_returned
    FROM order_items AS it
    JOIN products AS p USING (product_id)
    JOIN categories AS l3 ON l3.category_id = p.category_id
    JOIN categories AS l2 ON l2.category_id = l3.parent_category_id
    JOIN markets AS k ON k.market_code = v_o.market_code
    JOIN commission_rates AS cr ON cr.market_code = v_o.market_code AND cr.category_id = l2.parent_category_id AND cr.shop_type = v_shop.shop_type
         AND (v_o.ordered_at AT TIME ZONE k.timezone)::DATE >= cr.effective_from AND (cr.effective_to IS NULL OR (v_o.ordered_at AT TIME ZONE k.timezone)::DATE <= cr.effective_to)
    LEFT JOIN (SELECT ri.order_item_id, SUM(ri.quantity) AS quantity FROM returns AS rt JOIN return_items AS ri USING (return_id)
               WHERE rt.order_id = v_o.order_id AND rt.status = 'refunded' GROUP BY ri.order_item_id) AS x USING (order_item_id)
    WHERE it.order_id = v_o.order_id;
    SELECT COALESCE(SUM(refund_amount), 0) INTO v_to_buyer FROM returns WHERE order_id = v_o.order_id AND status = 'refunded';
    SELECT pm.fee_rate INTO v_rate_fee FROM checkouts AS c JOIN payment_methods AS pm USING (payment_method_id) WHERE c.checkout_id = v_o.checkout_id;
    SELECT shipping_cost INTO v_cost FROM shipments WHERE order_id = v_o.order_id;
    v_commission := ROUND(v_weighted * (v_o.items_amount - v_o.shop_voucher_amount) / v_o.items_amount, 2);
    v_refund := ROUND(v_returned * (v_o.items_amount - v_o.shop_voucher_amount) / v_o.items_amount, 2);
    v_service := ROUND((CASE WHEN v_shop.in_free_shipping_programme THEN 0.03 ELSE 0 END + CASE WHEN v_shop.in_cashback_programme THEN 0.02 ELSE 0 END)
                       * (v_o.items_amount - v_o.shop_voucher_amount - v_refund), 2);
    v_transaction := ROUND(v_rate_fee * (v_o.total_amount - v_to_buyer), 2);
    v_escrow := v_o.items_amount - v_o.shop_voucher_amount - v_refund - v_commission - v_service - v_transaction + v_o.shipping_fee - v_cost;
    -- Nothing to release would mean a wallet entry of nothing or less; such an order waits (none should exist).
    CONTINUE WHEN v_escrow IS NULL OR v_escrow <= 0;
    UPDATE orders SET status = 'completed', completed_at = v_now WHERE order_id = v_o.order_id;
    INSERT INTO order_status_history (order_id, from_status, to_status, changed_at) VALUES (v_o.order_id, 'delivered', 'completed', v_now);
    INSERT INTO order_settlements (order_id, shop_id, currency_code, items_amount, shop_voucher_amount, refund_amount, commission_fee, service_fee, transaction_fee,
                                   shipping_fee_paid_by_buyer, shipping_rebate_from_platform, actual_shipping_cost, escrow_amount, released_at, created_at)
    VALUES (v_o.order_id, v_o.shop_id, v_o.currency_code, v_o.items_amount, v_o.shop_voucher_amount, v_refund, v_commission, v_service, v_transaction,
            v_o.shipping_fee - v_o.shipping_discount_amount, v_o.shipping_discount_amount, v_cost, v_escrow, v_now, v_now);
    INSERT INTO shop_wallet_transactions (shop_id, transaction_type, amount, order_id, created_at) VALUES (v_o.shop_id, 'order_income', v_escrow, v_o.order_id, v_now);
    UPDATE shops SET wallet_balance = wallet_balance + v_escrow WHERE shop_id = v_o.shop_id;
    IF v_shop.in_cashback_programme THEN
      v_coins := GREATEST(1, LEAST(500, FLOOR(v_o.items_amount * 0.02 / c_coin[m])))::INT;
      INSERT INTO coin_transactions (user_id, transaction_type, coins, order_id, created_at) VALUES (v_o.user_id, 'earned_order', v_coins, v_o.order_id, v_now);
      UPDATE users SET coin_balance = coin_balance + v_coins WHERE user_id = v_o.user_id;
    END IF;
    UPDATE affiliate_conversions SET status = 'approved' WHERE order_id = v_o.order_id AND status = 'pending';
    n_completed := n_completed + 1;
  END LOOP;

  RAISE NOTICE '% paid, % unpaid expired, % shipped, % parcel scans, % delivered, % completed, % cancelled, % return steps%',
    n_paid, n_expired, n_shipped, n_scans, n_delivered, n_completed, n_cancelled, n_returns, v_extra;
END $$;
