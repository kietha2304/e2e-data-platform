-- One round of simulated marketplace activity. The traffic service runs it in
-- a loop, as the application account, to stand in for the application that
-- writes to the production database.
--
-- The service runs a round every TRAFFIC_INTERVAL_SECONDS (.env). What is new
-- in a round does not grow with that interval: a longer one means fewer new
-- orders a day. Two things happen in a round:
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
  -- Makes a round busier than the size of the database calls for: PGOPTIONS='-c marketplace.traffic_boost=20'.
  v_boost FLOAT8 := COALESCE(NULLIF(CURRENT_SETTING('marketplace.traffic_boost', TRUE), ''), '1')::FLOAT8;
  v_rate FLOAT8; -- how busy this round is: the scale times the time of day and the day's sale
  v_new FLOAT8; -- the same for new things: nothing new starts in the first seconds of an hour
  v_cap INT; -- most steps of one kind a round takes from the backlog

  -- The markets, and what differs between them. confirm: days after delivery
  -- before an order completes by itself. cod: share of checkouts paid on
  -- delivery. refused: share of those parcels the buyer refuses. coin: value
  -- of a loyalty coin. ship: a standard parcel's delivery charge. unit: the
  -- smallest round amount of money. usd: US dollars per unit of money. share:
  -- the market's part of all searches.
  c_markets CONSTANT TEXT[] := ARRAY['ID', 'VN', 'TH', 'PH', 'MY', 'SG'];
  c_confirm CONSTANT INT[] := ARRAY[2, 3, 3, 3, 4, 4];
  c_cod CONSTANT FLOAT8[] := ARRAY[0.35, 0.55, 0.40, 0.60, 0.20, 0.03];
  c_refused CONSTANT FLOAT8[] := ARRAY[0.075, 0.085, 0.065, 0.095, 0.060, 0.060];
  c_coin CONSTANT NUMERIC[] := ARRAY[160, 250, 0.3509, 0.5814, 0.0444, 0.0134];
  c_ship CONSTANT NUMERIC[] := ARRAY[12000, 21000, 39, 70, 5.8, 2.1];
  c_unit CONSTANT NUMERIC[] := ARRAY[500, 1000, 1, 1, 0.1, 0.1];
  c_usd CONSTANT NUMERIC[] := ARRAY[0.0000625, 0.0000400, 0.0285, 0.0172, 0.2250, 0.7450];
  c_share CONSTANT NUMERIC[] := ARRAY[0.34, 0.20, 0.15, 0.14, 0.11, 0.06];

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
  -- The basket a buyer fills, and the lines and vouchers of the order being built from it.
  b_variant BIGINT[]; b_quantity INT[];
  l_variant BIGINT[]; l_product BIGINT[]; l_quantity INT[]; l_price NUMERIC[]; l_original NUMERIC[]; l_source TEXT[]; l_campaign BIGINT[]; l_centre BIGINT[];
  w_voucher BIGINT[]; w_amount NUMERIC[]; w_funder TEXT[];
  -- What the round adds to today's traffic: the product, the units put in a cart, and the visitors.
  t_product BIGINT[] := '{}';
  t_units INT[] := '{}';
  t_visitors INT[] := '{}';

  r RECORD;
  r2 RECORD;
  v_o orders%ROWTYPE;
  v_shop shops%ROWTYPE;
  v_user users%ROWTYPE;
  m INT; -- position of the market in c_markets
  i INT; j INT; n INT;
  h1 FLOAT8; h2 FLOAT8; h3 FLOAT8; h4 FLOAT8;
  v_id BIGINT; v_id2 BIGINT; v_shipment BIGINT; v_payment BIGINT; v_checkout BIGINT; v_order BIGINT; v_item BIGINT; v_cart BIGINT;
  v_product BIGINT; v_variant BIGINT; v_campaign BIGINT; v_ad BIGINT; v_live BIGINT; v_affiliate BIGINT;
  v_code TEXT; v_text TEXT; v_city TEXT; v_zone TEXT; v_market TEXT; v_currency TEXT; v_source TEXT; v_status TEXT;
  v_days FLOAT8; v_due TIMESTAMPTZ; v_day DATE;
  v_amount NUMERIC; v_items NUMERIC; v_total NUMERIC; v_fee NUMERIC; v_rate_fee NUMERIC; v_cost NUMERIC; v_balance NUMERIC; v_lot NUMERIC; v_price NUMERIC;
  v_shop_voucher NUMERIC; v_platform_voucher NUMERIC; v_shipping_discount NUMERIC; v_coin_amount NUMERIC;
  v_weighted NUMERIC; v_returned NUMERIC; v_refund NUMERIC; v_to_buyer NUMERIC; v_commission NUMERIC; v_service NUMERIC; v_transaction NUMERIC; v_escrow NUMERIC;
  v_coins INT; v_units INT; v_lines INT; v_weight INT; v_quantity INT; v_max INT;
  v_kind TEXT; v_platform TEXT; v_sale BIGINT; v_sale_type TEXT; v_ad_line INT; v_method BIGINT; v_address BIGINT; v_channel BIGINT; v_centre BIGINT;
  v_checkout_total NUMERIC; v_checkout_orders INT; v_line1 TEXT; v_district TEXT; v_postal TEXT;
  n_from_cart INT; n_buy_now INT; n_reviews INT := 0; n_users INT := 0;
  v_is_cod BOOLEAN; v_full BOOLEAN; v_found BOOLEAN;
  max_user BIGINT; max_product BIGINT; max_item BIGINT; max_checkout BIGINT; max_shop BIGINT; max_variant BIGINT; max_order BIGINT; max_click BIGINT;
  -- What the round did, for its one line of output.
  n_paid INT := 0; n_expired INT := 0; n_shipped INT := 0; n_scans INT := 0; n_delivered INT := 0; n_completed INT := 0; n_cancelled INT := 0;
  n_returns INT := 0; n_clicks INT := 0; n_carts INT := 0; n_checkouts INT := 0; n_orders INT := 0;
  v_extra TEXT := '';
BEGIN
  -- The database sits in memory and on an SSD, where a lookup by id costs little
  -- more than reading on. Told so, the planner looks up the orders it needs
  -- instead of reading all of them, which takes 40% off a round.
  PERFORM SET_CONFIG('random_page_cost', '1.1', TRUE);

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
  -- What happens in the first two seconds of an hour could fall on either side
  -- of a midnight somewhere, and with it on the wrong day of the daily tables.
  v_new := CASE WHEN EXTRACT(MINUTE FROM v_now) = 0 AND EXTRACT(SECOND FROM v_now) < 2 THEN 0 ELSE v_rate * v_boost END;
  v_cap := GREATEST(4, CEIL(60 * v_scale * GREATEST(1, v_boost)))::INT;

  SELECT MAX(user_id) INTO max_user FROM users;
  SELECT MAX(product_id) INTO max_product FROM products;
  SELECT MAX(variant_id) INTO max_variant FROM product_variants;
  SELECT MAX(order_item_id) INTO max_item FROM order_items;
  SELECT MAX(checkout_id) INTO max_checkout FROM checkouts;
  SELECT MAX(order_id) INTO max_order FROM orders;
  SELECT MAX(ad_click_id) INTO max_click FROM ad_clicks;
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
        q_cancel := q_cancel || v_id; q_cancel_reason := q_cancel_reason || 'payment_timeout'::TEXT; q_cancel_by := q_cancel_by || 'system'::TEXT;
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
           o.total_amount, o.checkout_id, c.payment_method_id, o.currency_code, o.shipping_address_id, lc.service_level, lc.min_days, lc.max_days
    FROM shipments AS s
    JOIN orders AS o USING (order_id)
    JOIN checkouts AS c USING (checkout_id)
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
          q_cancel := q_cancel || r.order_id; q_cancel_reason := q_cancel_reason || 'delivery_failed'::TEXT; q_cancel_by := q_cancel_by || 'system'::TEXT;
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
      q_cancel := q_cancel || r.order_id; q_cancel_reason := q_cancel_reason || 'parcel_lost'::TEXT; q_cancel_by := q_cancel_by || 'system'::TEXT;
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
    ELSIF h1 < (CASE WHEN r.is_cross_border THEN 0.045 ELSE 0.029 END) THEN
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
    ELSIF v_now >= r.delivered_at + INTERVAL '1 hour' * 24 * v_max * (CASE WHEN h3 < 0.6 THEN 0.98 * POWER(h4, 1.5) ELSE 1 END) THEN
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
      IF v_now >= r.updated_at + INTERVAL '1 hour' * 24 * (CASE WHEN r.return_type = 'refund_only' THEN 0.1 + 0.9 * h3 ELSE 3 + 5 * h3 END) THEN v_status := 'refunded'; END IF;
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
      q_cancel := q_cancel || r.order_id; q_cancel_reason := q_cancel_reason || 'returned'::TEXT; q_cancel_by := q_cancel_by || 'system'::TEXT;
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

  -- ======================================================== new things happen
  -- Buyers and what they look at are drawn from what is already there: a past
  -- order line picked at random is most often one of a large shop's best
  -- sellers, so new sales fall on shops and products the way the seeded ones do.

  -- ------------------------------------------------------ ad clicks
  -- Clicks that lead to nothing. Those that lead to an order are added below.
  FOR i IN 1..FLOOR(1.74 * v_new + RANDOM())::INT LOOP
    SELECT a.ad_id, s.market_code INTO v_ad, v_market
    FROM (SELECT GREATEST(1, max_click - FLOOR(RANDOM() * LEAST(max_click, 1000 + 300000 * v_scale))::BIGINT) AS ad_click_id FROM GENERATE_SERIES(1, 20)) AS x
    JOIN ad_clicks AS c USING (ad_click_id)
    JOIN ads AS a USING (ad_id)
    JOIN ad_campaigns AS k USING (ad_campaign_id)
    JOIN shops AS s USING (shop_id)
    JOIN products AS p ON p.product_id = a.product_id
    WHERE a.status = 'active' AND k.status = 'ongoing' AND k.starts_at < v_before AND COALESCE(k.ends_at, 'infinity') > v_now AND s.status = 'active' AND p.status = 'active'
    LIMIT 1;
    CONTINUE WHEN NOT FOUND;
    SELECT u.user_id INTO v_id
    FROM (SELECT 1 + FLOOR(RANDOM() * max_user)::BIGINT AS user_id FROM GENERATE_SERIES(1, 80)) AS x
    JOIN users AS u USING (user_id)
    WHERE u.market_code = v_market AND u.status = 'active' AND u.created_at < v_before
    LIMIT 1;
    CONTINUE WHEN NOT FOUND;
    q_click_ad := q_click_ad || v_ad; q_click_user := q_click_user || v_id; q_click_item := q_click_item || NULL::BIGINT; q_click_order := q_click_order || NULL::BIGINT;
  END LOOP;

  -- ------------------------------------------------- carts and checkouts
  -- Three kinds of basket: a cart filled earlier that is checked out now, a
  -- purchase without a cart, and a new cart that is left for later.
  n_from_cart := FLOOR(0.43 * v_new + RANDOM())::INT;
  n_buy_now := FLOOR(0.17 * v_new + RANDOM())::INT;
  FOR i IN 1..n_from_cart + n_buy_now + FLOOR(0.73 * v_new + RANDOM())::INT LOOP
    v_kind := CASE WHEN i <= n_from_cart THEN 'from_cart' WHEN i <= n_from_cart + n_buy_now THEN 'buy_now' ELSE 'cart' END;
    b_variant := '{}'; b_quantity := '{}'; v_cart := NULL;

    IF v_kind = 'from_cart' THEN
      SELECT c.cart_id, c.user_id, c.platform INTO v_cart, v_id, v_platform
      FROM (SELECT cart_id, user_id, platform FROM carts WHERE status = 'active' AND updated_at < v_now - INTERVAL '2 minutes' ORDER BY updated_at DESC LIMIT 300) AS c
      JOIN users AS u USING (user_id)
      WHERE u.status = 'active'
      ORDER BY RANDOM() LIMIT 1;
      IF FOUND THEN
        -- Three times in four the buyer takes everything, else only what is from one of the shops.
        v_found := RANDOM() < 0.75;
        SELECT ARRAY_AGG(x.variant_id), ARRAY_AGG(x.quantity) INTO b_variant, b_quantity
        FROM (SELECT ci.variant_id, ci.quantity, p.shop_id, MIN(p.shop_id) OVER () AS first_shop_id
              FROM cart_items AS ci JOIN product_variants AS v USING (variant_id) JOIN products AS p USING (product_id) WHERE ci.cart_id = v_cart) AS x
        WHERE v_found OR x.shop_id = x.first_shop_id;
      ELSE
        v_kind := 'buy_now';
      END IF;
    END IF;

    IF v_kind <> 'from_cart' THEN
      -- A fifth of buyers signed up in the last weeks, half belong to a loyal
      -- twelfth of the users, the others are anyone.
      h1 := RANDOM();
      SELECT u.user_id, u.signup_platform INTO v_id, v_platform
      FROM (
        SELECT CASE WHEN h1 < 0.20 THEN max_user - FLOOR(RANDOM() * 0.03 * max_user)::BIGINT
                    WHEN h1 < 0.70 THEN 1200 * FLOOR(RANDOM() * (max_user / 1200))::BIGINT + 1 + FLOOR(RANDOM() * 100)::BIGINT
                    ELSE 1 + FLOOR(RANDOM() * max_user)::BIGINT END AS user_id
        FROM GENERATE_SERIES(1, 10)
      ) AS x
      JOIN users AS u USING (user_id)
      WHERE u.status = 'active' AND u.created_at < v_before
      LIMIT 1;
      CONTINUE WHEN NOT FOUND;
    END IF;
    SELECT * INTO v_user FROM users WHERE user_id = v_id;
    m := ARRAY_POSITION(c_markets, v_user.market_code);
    SELECT timezone, currency_code INTO v_zone, v_currency FROM markets WHERE market_code = v_user.market_code;

    IF v_kind <> 'from_cart' THEN
      -- One to four shops, and one to five lines from each.
      h1 := RANDOM();
      FOR j IN 1..CASE WHEN h1 < 0.77 THEN 1 WHEN h1 < 0.93 THEN 2 WHEN h1 < 0.98 THEN 3 ELSE 4 END LOOP
        SELECT s.shop_id, p.product_id INTO v_id, v_product
        FROM (SELECT GREATEST(1, max_item - FLOOR(RANDOM() * LEAST(max_item, 5000 + 600000 * v_scale))::BIGINT) AS order_item_id FROM GENERATE_SERIES(1, 80)) AS x
        JOIN order_items AS it USING (order_item_id)
        JOIN products AS p USING (product_id)
        JOIN shops AS s USING (shop_id)
        WHERE s.market_code = v_user.market_code AND s.status = 'active' AND p.status = 'active' AND s.owner_user_id <> v_user.user_id
        LIMIT 1;
        CONTINUE WHEN NOT FOUND;
        h2 := RANDOM();
        FOR n IN 1..CASE WHEN h2 < 0.52 THEN 1 WHEN h2 < 0.79 THEN 2 WHEN h2 < 0.91 THEN 3 WHEN h2 < 0.96 THEN 4 ELSE 5 END LOOP
          h3 := RANDOM(); h4 := RANDOM();
          -- The first line is the product that was drawn, but one time in seven any
          -- of the shop's, like the other lines: that is how new listings first sell.
          -- Older listings of a shop have the lower ids and sell best.
          IF n > 1 OR RANDOM() < 0.15 THEN
            SELECT x.product_id INTO v_product
            FROM (SELECT product_id, ROW_NUMBER() OVER (ORDER BY product_id) - 1 AS position, COUNT(*) OVER () AS listings FROM products WHERE shop_id = v_id AND status = 'active') AS x
            WHERE x.position = FLOOR(x.listings * POWER(h3, 2.4));
          END IF;
          SELECT x.variant_id INTO v_variant
          FROM (SELECT variant_id, ROW_NUMBER() OVER (ORDER BY variant_id) - 1 AS position, COUNT(*) OVER () AS variants FROM product_variants WHERE product_id = v_product AND is_active) AS x
          WHERE x.position = FLOOR(x.variants * POWER(h4, 1.6));
          CONTINUE WHEN v_variant IS NULL OR v_variant = ANY (b_variant);
          h3 := RANDOM();
          b_variant := b_variant || v_variant;
          b_quantity := b_quantity || CASE WHEN h3 < 0.80 THEN 1 WHEN h3 < 0.93 THEN 2 WHEN h3 < 0.975 THEN 3 ELSE 4 + FLOOR(RANDOM() * 3)::INT END;
        END LOOP;
      END LOOP;
    END IF;
    CONTINUE WHEN COALESCE(ARRAY_LENGTH(b_variant, 1), 0) = 0;

    IF v_kind = 'cart' THEN
      INSERT INTO carts (user_id, platform, status, created_at, updated_at) VALUES (v_user.user_id, v_platform, 'active', v_now, v_now) RETURNING cart_id INTO v_cart;
      INSERT INTO cart_items (cart_id, variant_id, quantity, unit_price, created_at, updated_at)
      SELECT v_cart, x.variant_id, x.quantity, v.price, v_now, v_now FROM UNNEST(b_variant, b_quantity) AS x(variant_id, quantity) JOIN product_variants AS v USING (variant_id);
      SELECT t_product || ARRAY_AGG(v.product_id), t_units || ARRAY_AGG(x.quantity), t_visitors || ARRAY_AGG(1 + FLOOR(RANDOM() * 3)::INT) INTO t_product, t_units, t_visitors
      FROM UNNEST(b_variant, b_quantity) AS x(variant_id, quantity) JOIN product_variants AS v USING (variant_id);
      n_carts := n_carts + 1;
      CONTINUE;
    END IF;

    -- What was left in a cart may no longer be on sale.
    CONTINUE WHEN NOT EXISTS (
      SELECT 1 FROM product_variants AS v JOIN products AS p USING (product_id) JOIN shops AS s USING (shop_id)
      WHERE v.variant_id = ANY (b_variant) AND v.is_active AND p.status = 'active' AND s.status = 'active');

    -- Most buyers either always or never pay on delivery; the rest decide each time.
    v_is_cod := CASE WHEN RANDOM() < 0.7 THEN (HASHINT8(v_user.user_id * 97 + 41) & 65535) / 65536.0 ELSE RANDOM() END < c_cod[m];
    IF v_is_cod THEN
      SELECT payment_method_id INTO v_method FROM payment_methods WHERE market_code = v_user.market_code AND method_type = 'cod' AND is_active LIMIT 1;
    ELSE
      -- The method of some earlier prepaid checkout in the market, which keeps their shares.
      SELECT c.payment_method_id INTO v_method
      FROM (SELECT GREATEST(1, max_checkout - FLOOR(RANDOM() * LEAST(max_checkout, 5000 + 400000 * v_scale))::BIGINT) AS checkout_id FROM GENERATE_SERIES(1, 80)) AS x
      JOIN checkouts AS c USING (checkout_id)
      JOIN payment_methods AS pm USING (payment_method_id)
      WHERE c.market_code = v_user.market_code AND pm.method_type <> 'cod'
      LIMIT 1;
      IF NOT FOUND THEN
        SELECT payment_method_id INTO v_method FROM payment_methods WHERE market_code = v_user.market_code AND method_type <> 'cod' AND is_active ORDER BY RANDOM() LIMIT 1;
      END IF;
    END IF;
    -- A buyer with a second address sends a third of their orders there.
    SELECT address_id INTO v_address FROM user_addresses WHERE user_id = v_user.user_id ORDER BY CASE WHEN is_default THEN 0.35 ELSE RANDOM() END LIMIT 1;
    CONTINUE WHEN v_address IS NULL;
    -- The platform's sale of the moment, if there is one.
    v_sale := NULL; v_sale_type := NULL;
    SELECT campaign_id, campaign_type INTO v_sale, v_sale_type FROM platform_campaigns
    WHERE market_code = v_user.market_code AND starts_at < v_before AND ends_at > v_now ORDER BY (campaign_type = 'double_day') DESC, campaign_id LIMIT 1;

    INSERT INTO checkouts (user_id, cart_id, market_code, platform, payment_method_id, currency_code, order_count, total_amount, created_at, updated_at)
    VALUES (v_user.user_id, v_cart, v_user.market_code, v_platform, v_method, v_currency, 1, 0, v_now, v_now)
    RETURNING checkout_id INTO v_checkout;
    UPDATE carts SET status = 'checked_out' WHERE cart_id = v_cart;
    v_checkout_total := 0; v_checkout_orders := 0;

    -- One order per shop.
    FOR v_shop IN
      SELECT s.* FROM shops AS s
      WHERE s.status = 'active' AND s.shop_id IN (SELECT p.shop_id FROM product_variants AS v JOIN products AS p USING (product_id)
                                                  WHERE v.variant_id = ANY (b_variant) AND v.is_active AND p.status = 'active')
      ORDER BY s.shop_id
    LOOP
      l_variant := '{}'; l_product := '{}'; l_quantity := '{}'; l_price := '{}'; l_original := '{}'; l_source := '{}'; l_campaign := '{}'; l_centre := '{}';
      v_items := 0; v_weight := 0; v_max := 1; v_ad := NULL; v_ad_line := NULL;
      FOR r IN
        SELECT v.variant_id, v.product_id, v.price, v.original_price, p.days_to_ship, p.weight_grams, x.quantity, l.quantity_on_hand, l.reorder_point, l.fulfilment_centre_id
        FROM UNNEST(b_variant, b_quantity) AS x(variant_id, quantity)
        JOIN product_variants AS v USING (variant_id)
        JOIN products AS p USING (product_id)
        JOIN inventory_levels AS l USING (variant_id)
        WHERE p.shop_id = v_shop.shop_id AND p.status = 'active' AND v.is_active
        ORDER BY v.variant_id
      LOOP
        -- The campaign price if the product takes part in the sale of the moment, else
        -- the shop's own promotion price, else the regular one. Whether a product takes
        -- part depends on the product and the sale only, so that all its variants agree.
        v_price := r.price; v_text := 'regular'; v_campaign := NULL; v_amount := NULL;
        IF v_sale IS NOT NULL THEN
          SELECT campaign_price, status INTO v_amount, v_status FROM campaign_products WHERE campaign_id = v_sale AND variant_id = r.variant_id LIMIT 1;
          IF NOT FOUND AND (HASHINT8(r.product_id * 1000003 + v_sale) & 65535) / 65536.0
                           < (CASE v_sale_type WHEN 'double_day' THEN 0.80 WHEN 'payday' THEN 0.62 WHEN 'brand_day' THEN 0.58 ELSE 0.55 END) THEN
            v_amount := GREATEST(c_unit[m], ROUND(r.price * (0.90 - 0.35 * (HASHINT8(r.product_id * 31 + v_sale) & 65535) / 65536.0) / c_unit[m]) * c_unit[m]);
            v_status := 'approved';
            IF v_amount < r.price THEN
              INSERT INTO campaign_products (campaign_id, variant_id, campaign_price, campaign_stock, status, created_at, updated_at)
              VALUES (v_sale, r.variant_id, v_amount, 10 + FLOOR(RANDOM() * 60)::INT, 'approved', v_before, v_now);
            END IF;
          END IF;
          IF v_status = 'approved' AND v_amount < r.price THEN v_price := v_amount; v_text := 'campaign'; v_campaign := v_sale; END IF;
        END IF;
        IF v_campaign IS NULL THEN
          SELECT MIN(pi.promotion_price) INTO v_amount FROM shop_promotions AS sp JOIN shop_promotion_items AS pi USING (shop_promotion_id)
          WHERE sp.shop_id = v_shop.shop_id AND sp.status IN ('upcoming', 'ongoing') AND sp.starts_at <= v_now AND sp.ends_at > v_now AND pi.variant_id = r.variant_id;
          IF v_amount < r.price THEN v_price := v_amount; v_text := 'shop_promotion'; END IF;
        END IF;

        -- At most one line of an order is credited to an ad; search ads win far more often.
        IF v_ad IS NULL THEN
          SELECT a.ad_id, k.campaign_type INTO v_id, v_code FROM ad_campaigns AS k JOIN ads AS a USING (ad_campaign_id)
          WHERE k.shop_id = v_shop.shop_id AND a.product_id = r.product_id AND a.status = 'active' AND k.status = 'ongoing' AND k.starts_at < v_before AND COALESCE(k.ends_at, 'infinity') > v_now
          ORDER BY RANDOM() LIMIT 1;
          IF FOUND AND RANDOM() < (CASE v_code WHEN 'search' THEN 0.315 WHEN 'discovery' THEN 0.15 ELSE 0.095 END) THEN
            v_ad := v_id; v_ad_line := COALESCE(ARRAY_LENGTH(l_variant, 1), 0) + 1;
          END IF;
        END IF;

        -- The stock is taken now. If there is not enough, the seller restocked just in time.
        v_quantity := 0;
        IF r.quantity_on_hand < r.quantity THEN
          v_quantity := r.quantity + GREATEST(5, r.reorder_point * 5);
          INSERT INTO inventory_movements (variant_id, fulfilment_centre_id, movement_type, quantity, created_at) VALUES (r.variant_id, r.fulfilment_centre_id, 'restock', v_quantity, v_before);
        END IF;
        UPDATE inventory_levels SET quantity_on_hand = quantity_on_hand + v_quantity - r.quantity WHERE variant_id = r.variant_id;

        l_variant := l_variant || r.variant_id; l_product := l_product || r.product_id; l_quantity := l_quantity || r.quantity; l_price := l_price || v_price;
        l_original := l_original || r.original_price; l_source := l_source || v_text; l_campaign := l_campaign || v_campaign; l_centre := l_centre || r.fulfilment_centre_id;
        v_items := v_items + v_price * r.quantity; v_weight := v_weight + r.weight_grams * r.quantity; v_max := GREATEST(v_max, r.days_to_ship);
      END LOOP;
      CONTINUE WHEN COALESCE(ARRAY_LENGTH(l_variant, 1), 0) = 0;
      v_order := NEXTVAL(PG_GET_SERIAL_SEQUENCE('orders', 'order_id'));

      -- What led to the order: a live stream that is on air, an affiliate's link, an ad, the sale, or search and browsing.
      v_live := NULL; v_affiliate := NULL;
      IF RANDOM() < 0.6 THEN
        SELECT live_session_id INTO v_live FROM live_sessions WHERE shop_id = v_shop.shop_id AND ended_at IS NULL AND started_at <= v_now ORDER BY live_session_id DESC LIMIT 1;
      END IF;
      h1 := RANDOM();
      IF v_live IS NULL AND h1 < 0.04 THEN
        -- Those with the most followers bring most of the orders.
        SELECT a.affiliate_id, CASE a.tier WHEN 'key_opinion_leader' THEN 0.08 WHEN 'premium' THEN 0.05 ELSE 0.03 END INTO v_affiliate, v_rate_fee
        FROM (SELECT * FROM affiliates WHERE market_code = v_user.market_code AND status = 'active' AND joined_at < v_now - INTERVAL '3 hours' ORDER BY RANDOM() LIMIT 4) AS a
        ORDER BY a.follower_count DESC LIMIT 1;
      END IF;
      v_source := CASE WHEN v_live IS NOT NULL THEN 'live' WHEN v_affiliate IS NOT NULL THEN 'affiliate' WHEN v_ad IS NOT NULL THEN 'ads' WHEN 'campaign' = ANY (l_source) THEN 'campaign'
                       WHEN h1 < 0.36 THEN 'search' ELSE 'organic' END;

      -- A cross-border shop uses the market's cross-border service; for the
      -- others, the service of some earlier order in the market.
      IF v_shop.is_cross_border THEN
        SELECT logistics_channel_id, service_level INTO v_channel, v_code FROM logistics_channels WHERE market_code = v_user.market_code AND service_level = 'cross_border' LIMIT 1;
      ELSE
        SELECT lc.logistics_channel_id, lc.service_level INTO v_channel, v_code
        FROM (SELECT GREATEST(1, max_order - FLOOR(RANDOM() * LEAST(max_order, 5000 + 400000 * v_scale))::BIGINT) AS order_id FROM GENERATE_SERIES(1, 80)) AS x
        JOIN orders AS o USING (order_id)
        JOIN logistics_channels AS lc USING (logistics_channel_id)
        WHERE o.market_code = v_user.market_code AND lc.service_level <> 'cross_border' AND (lc.supports_cod OR NOT v_is_cod)
        LIMIT 1;
        IF NOT FOUND THEN
          SELECT logistics_channel_id, service_level INTO v_channel, v_code FROM logistics_channels WHERE market_code = v_user.market_code AND service_level = 'standard' AND is_platform_owned LIMIT 1;
        END IF;
      END IF;
      v_fee := c_ship[m] * (1 + 0.3 * LEAST(8, v_weight / 1000)) * CASE v_code WHEN 'economy' THEN 0.8 WHEN 'express' THEN 1.5 WHEN 'same_day' THEN 2.0 WHEN 'cross_border' THEN 1.2 ELSE 1 END;
      v_fee := GREATEST(c_unit[m], ROUND(v_fee / c_unit[m]) * c_unit[m]);

      -- Vouchers: the shop's, one of the platform's and one for the delivery, each used once per user.
      v_shop_voucher := 0; v_platform_voucher := 0; v_shipping_discount := 0;
      w_voucher := '{}'; w_amount := '{}'; w_funder := '{}';
      h1 := RANDOM(); h2 := RANDOM(); h3 := RANDOM();
      FOR r IN
        SELECT DISTINCT ON (x.kind) x.*
        FROM (
          SELECT v.*, CASE WHEN v.issuer_type = 'shop' THEN 'shop' WHEN v.voucher_type = 'free_shipping' THEN 'shipping' ELSE 'platform' END AS kind
          FROM vouchers AS v
          WHERE v.market_code = v_user.market_code AND (v.shop_id IS NULL OR v.shop_id = v_shop.shop_id) AND v.starts_at < v_before AND v.ends_at > v_now
            AND v.min_spend <= v_items AND v.claimed_count < v.total_quantity
        ) AS x
        WHERE CASE x.kind WHEN 'shop' THEN h1 < 0.25 WHEN 'platform' THEN h2 < CASE WHEN v_sale_type = 'double_day' THEN 0.34 ELSE 0.10 END
                          ELSE v_shop.in_free_shipping_programme AND h3 < 0.32 END
          AND NOT EXISTS (SELECT 1 FROM voucher_claims AS c WHERE c.user_id = v_user.user_id AND c.voucher_id = x.voucher_id AND c.status <> 'claimed')
        ORDER BY x.kind, x.min_spend DESC, x.voucher_id
      LOOP
        v_amount := CASE r.voucher_type WHEN 'fixed_amount' THEN r.discount_value WHEN 'percentage' THEN LEAST(r.max_discount_amount, ROUND(v_items * r.discount_value / 100, 2))
                                        ELSE LEAST(v_fee, r.discount_value) END;
        IF r.kind = 'shop' THEN v_shop_voucher := v_amount; ELSIF r.kind = 'platform' THEN v_platform_voucher := v_amount; ELSE v_shipping_discount := v_amount; END IF;
        w_voucher := w_voucher || r.voucher_id; w_amount := w_amount || v_amount; w_funder := w_funder || r.issuer_type;
        UPDATE voucher_claims SET status = 'used', used_at = v_now WHERE user_id = v_user.user_id AND voucher_id = r.voucher_id AND status = 'claimed';
        v_found := FOUND;
        IF NOT v_found THEN
          INSERT INTO voucher_claims (voucher_id, user_id, status, claimed_at, used_at, updated_at) VALUES (r.voucher_id, v_user.user_id, 'used', v_before, v_now, v_now);
        END IF;
        UPDATE vouchers SET used_count = used_count + 1, claimed_count = claimed_count + (NOT v_found)::INT WHERE voucher_id = r.voucher_id;
      END LOOP;

      -- One order in seven is partly paid with coins, for at most a quarter of the goods.
      v_coins := 0;
      IF RANDOM() < 0.14 THEN
        SELECT LEAST(FLOOR(0.8 * coin_balance), FLOOR((v_items - v_shop_voucher - v_platform_voucher) * 0.25 / c_coin[m]))::INT INTO v_coins FROM users WHERE user_id = v_user.user_id;
        IF ROUND(v_coins * c_coin[m], 2) <= 0 THEN v_coins := 0; END IF;
      END IF;
      v_coin_amount := ROUND(v_coins * c_coin[m], 2);
      v_total := v_items - v_shop_voucher - v_platform_voucher - v_coin_amount + v_fee - v_shipping_discount;

      INSERT INTO orders (order_id, order_sn, checkout_id, user_id, shop_id, market_code, shipping_address_id, logistics_channel_id, status, is_cod, source, currency_code,
                          items_amount, shop_voucher_amount, platform_voucher_amount, coins_redeemed_amount, shipping_fee, shipping_discount_amount, total_amount,
                          ship_by_at, ordered_at, created_at, updated_at)
      VALUES (v_order, TO_CHAR(v_now AT TIME ZONE 'UTC', 'YYMMDD') || v_user.market_code || LPAD(v_order::TEXT, 8, '0'), v_checkout, v_user.user_id, v_shop.shop_id, v_user.market_code,
              v_address, v_channel, CASE WHEN v_is_cod THEN 'to_ship' ELSE 'unpaid' END, v_is_cod, v_source, v_currency,
              v_items, v_shop_voucher, v_platform_voucher, v_coin_amount, v_fee, v_shipping_discount, v_total,
              CASE WHEN v_is_cod THEN v_now + INTERVAL '1 hour' * 24 * v_max END, v_now, v_now, v_now);
      INSERT INTO order_status_history (order_id, from_status, to_status, changed_at) VALUES (v_order, NULL, CASE WHEN v_is_cod THEN 'to_ship' ELSE 'unpaid' END, v_now);
      FOR j IN 1..ARRAY_LENGTH(l_variant, 1) LOOP
        INSERT INTO order_items (order_id, product_id, variant_id, quantity, original_price, unit_price, price_source, campaign_id, live_session_id, created_at, updated_at)
        VALUES (v_order, l_product[j], l_variant[j], l_quantity[j], l_original[j], l_price[j], l_source[j], l_campaign[j], v_live, v_now, v_now)
        RETURNING order_item_id INTO v_item;
        INSERT INTO inventory_movements (variant_id, fulfilment_centre_id, movement_type, quantity, order_item_id, created_at)
        VALUES (l_variant[j], l_centre[j], 'sale', -l_quantity[j], v_item, v_now);
        IF v_affiliate IS NOT NULL THEN
          INSERT INTO affiliate_conversions (affiliate_id, order_id, order_item_id, commission_rate, commission_amount, status, clicked_at, created_at, updated_at)
          VALUES (v_affiliate, v_order, v_item, v_rate_fee, ROUND(v_rate_fee * l_price[j] * l_quantity[j], 2), 'pending', v_now - INTERVAL '1 second' * (30 + 7200 * h1), v_now, v_now);
        END IF;
        IF j = v_ad_line THEN
          q_click_ad := q_click_ad || v_ad; q_click_user := q_click_user || v_user.user_id; q_click_item := q_click_item || v_item; q_click_order := q_click_order || v_order;
        END IF;
        -- One to six visitors in a hundred buy.
        t_product := t_product || l_product[j]; t_units := t_units || l_quantity[j]; t_visitors := t_visitors || CEIL(1 / (0.012 + 0.05 * RANDOM()))::INT;
      END LOOP;
      INSERT INTO order_vouchers (order_id, voucher_id, discount_amount, funded_by, created_at)
      SELECT v_order, x.voucher_id, x.amount, x.funder, v_now FROM UNNEST(w_voucher, w_amount, w_funder) AS x(voucher_id, amount, funder);
      IF v_coins > 0 THEN
        INSERT INTO coin_transactions (user_id, transaction_type, coins, order_id, created_at) VALUES (v_user.user_id, 'spent_order', -v_coins, v_order, v_now);
        UPDATE users SET coin_balance = coin_balance - v_coins WHERE user_id = v_user.user_id;
      END IF;

      -- One buyer in nine follows the shop, and one in eight writes to it: about the order, or about the goods before it.
      IF RANDOM() < 0.11 AND NOT EXISTS (SELECT 1 FROM shop_follows WHERE shop_id = v_shop.shop_id AND user_id = v_user.user_id) THEN
        INSERT INTO shop_follows (user_id, shop_id, is_active, created_at, updated_at) VALUES (v_user.user_id, v_shop.shop_id, TRUE, v_now, v_now);
        UPDATE shops SET follower_count = follower_count + 1 WHERE shop_id = v_shop.shop_id;
      END IF;
      IF RANDOM() < 0.13 THEN
        INSERT INTO chat_conversations (user_id, shop_id, order_id, buyer_messages, started_at, last_message_at, updated_at)
        VALUES (v_user.user_id, v_shop.shop_id, CASE WHEN RANDOM() < 0.54 THEN v_order END, 1 + FLOOR(POWER(RANDOM(), 2) * 6)::INT, v_now, v_now, v_now);
      END IF;
      v_checkout_total := v_checkout_total + v_total; v_checkout_orders := v_checkout_orders + 1;
    END LOOP;
    UPDATE checkouts SET total_amount = v_checkout_total, order_count = v_checkout_orders WHERE checkout_id = v_checkout;
    n_checkouts := n_checkouts + 1; n_orders := n_orders + v_checkout_orders;
  END LOOP;

  -- ------------------------------------------------- the clicks, recorded
  -- A click costs around the ad's usual price and never more than the bid. It
  -- is paid from the shop's ad credit, which the shop tops up when it runs
  -- out: by bank, or from its wallet. The day's spend is one ledger row that
  -- grows through the day; its created_at moves along so that batch ingestion
  -- picks the new amount up.
  FOR i IN 1..COALESCE(ARRAY_LENGTH(q_click_ad, 1), 0) LOOP
    SELECT a.ad_id, a.product_id, k.shop_id, k.campaign_type, s.market_code, s.ad_credit_balance, s.wallet_balance, mk.timezone INTO r
    FROM ads AS a JOIN ad_campaigns AS k USING (ad_campaign_id) JOIN shops AS s USING (shop_id) JOIN markets AS mk USING (market_code) WHERE a.ad_id = q_click_ad[i];
    m := ARRAY_POSITION(c_markets, r.market_code);
    v_day := (v_before AT TIME ZONE r.timezone)::DATE;
    v_id := NULL; v_price := NULL;
    IF r.campaign_type = 'search' THEN
      SELECT ad_keyword_id, bid_amount INTO v_id, v_price FROM ad_keywords WHERE ad_id = r.ad_id ORDER BY status, RANDOM() LIMIT 1;
    END IF;
    SELECT SUM(spend) / NULLIF(SUM(clicks), 0) INTO v_cost FROM ad_daily_stats WHERE ad_id = r.ad_id;
    v_cost := LEAST(COALESCE(v_price, 'Infinity'), GREATEST(0.01, ROUND(COALESCE(v_cost, 0.04 / c_usd[m]) * (0.6 + 0.8 * RANDOM())::NUMERIC, CASE WHEN c_unit[m] >= 100 THEN 0 ELSE 2 END)));

    v_lot := 0;
    IF r.ad_credit_balance < v_cost THEN
      SELECT amount INTO v_lot FROM ad_credit_transactions WHERE shop_id = r.shop_id AND transaction_type = 'top_up' ORDER BY ad_credit_transaction_id DESC LIMIT 1;
      v_lot := GREATEST(COALESCE(v_lot, 0), ROUND(5 / c_usd[m] / (100 * c_unit[m])) * 100 * c_unit[m], CEIL(v_cost));
      INSERT INTO ad_credit_transactions (shop_id, transaction_type, amount, created_at) VALUES (r.shop_id, 'top_up', v_lot, v_before);
      IF r.wallet_balance > 2 * v_lot AND RANDOM() < 0.4 THEN
        INSERT INTO shop_wallet_transactions (shop_id, transaction_type, amount, created_at) VALUES (r.shop_id, 'ad_top_up', -v_lot, v_before);
        UPDATE shops SET wallet_balance = wallet_balance - v_lot WHERE shop_id = r.shop_id;
      END IF;
    END IF;
    UPDATE shops SET ad_credit_balance = ad_credit_balance + v_lot - v_cost WHERE shop_id = r.shop_id;
    UPDATE ad_credit_transactions SET amount = amount - v_cost, created_at = v_now
    WHERE shop_id = r.shop_id AND transaction_type = 'daily_spend' AND ((created_at - INTERVAL '1 second') AT TIME ZONE r.timezone)::DATE = v_day;
    IF NOT FOUND THEN
      INSERT INTO ad_credit_transactions (shop_id, transaction_type, amount, created_at) VALUES (r.shop_id, 'daily_spend', -v_cost, v_now);
    END IF;

    v_text := CASE r.campaign_type WHEN 'search' THEN 'search' WHEN 'shop' THEN 'shop_page' ELSE CASE WHEN RANDOM() < 0.6 THEN 'daily_discover' ELSE 'similar_products' END END;
    INSERT INTO ad_clicks (ad_id, ad_keyword_id, user_id, placement, cost, clicked_at) VALUES (r.ad_id, v_id, q_click_user[i], v_text, v_cost, v_before) RETURNING ad_click_id INTO v_id2;
    v_units := 0; v_amount := 0;
    IF q_click_item[i] IS NOT NULL THEN
      UPDATE order_items SET ad_click_id = v_id2 WHERE order_item_id = q_click_item[i] RETURNING quantity, quantity * unit_price INTO v_units, v_amount;
    END IF;
    INSERT INTO ad_daily_stats AS d (ad_id, stat_date, placement, impressions, clicks, spend, orders, items_sold, sales_amount, updated_at)
    VALUES (r.ad_id, v_day, v_text, CEIL(1 / (0.012 + 0.024 * RANDOM()))::INT, 1, v_cost, (v_units > 0)::INT, v_units, v_amount, v_now)
    ON CONFLICT (ad_id, stat_date, placement) DO UPDATE
    SET impressions = d.impressions + EXCLUDED.impressions, clicks = d.clicks + 1, spend = d.spend + EXCLUDED.spend, orders = d.orders + EXCLUDED.orders,
        items_sold = d.items_sold + EXCLUDED.items_sold, sales_amount = d.sales_amount + EXCLUDED.sales_amount;
    t_product := t_product || r.product_id; t_units := t_units || 0; t_visitors := t_visitors || 1;
    n_clicks := n_clicks + 1;
  END LOOP;

  -- ------------------------------------------------- today's traffic counts
  -- Products that were merely looked at, beside those that were carted,
  -- ordered or clicked in this round.
  FOR i IN 1..FLOOR(0.1 * v_new + RANDOM())::INT LOOP
    SELECT p.product_id INTO v_product
    FROM (SELECT 1 + FLOOR(RANDOM() * max_product)::BIGINT AS product_id FROM GENERATE_SERIES(1, 8)) AS x JOIN products AS p USING (product_id) JOIN shops AS s USING (shop_id)
    WHERE p.status = 'active' AND s.status = 'active' LIMIT 1;
    IF FOUND THEN t_product := t_product || v_product; t_units := t_units || 0; t_visitors := t_visitors || 1 + FLOOR(40 * POWER(RANDOM(), 3))::INT; END IF;
  END LOOP;
  INSERT INTO product_daily_traffic AS d (product_id, traffic_date, impressions, page_views, unique_visitors, add_to_carts, likes, updated_at)
  SELECT w.product_id, w.traffic_date, w.page_views * (6 + FLOOR(30 * RANDOM())::INT) + 1, w.page_views, w.visitors, w.add_to_carts, FLOOR(w.visitors * 0.05 * RANDOM())::INT, v_now
  FROM (
    SELECT z.*, CEIL(z.visitors * (1.05 + 0.9 * RANDOM()))::INT AS page_views
    FROM (
      SELECT y.product_id, y.traffic_date, y.add_to_carts, GREATEST(y.add_to_carts + 2, y.visitors)::INT AS visitors
      FROM (
        SELECT x.product_id, (v_now AT TIME ZONE mk.timezone)::DATE AS traffic_date, (SUM(x.units) + FLOOR(SUM(x.visitors) * (0.02 + 0.05 * RANDOM())))::INT AS add_to_carts, SUM(x.visitors) AS visitors
        FROM UNNEST(t_product, t_units, t_visitors) AS x(product_id, units, visitors)
        JOIN products AS p USING (product_id) JOIN shops AS s USING (shop_id) JOIN markets AS mk USING (market_code)
        GROUP BY x.product_id, mk.timezone
      ) AS y
    ) AS z
  ) AS w
  ORDER BY w.product_id
  ON CONFLICT (product_id, traffic_date) DO UPDATE
  SET impressions = d.impressions + EXCLUDED.impressions, page_views = d.page_views + EXCLUDED.page_views, unique_visitors = d.unique_visitors + EXCLUDED.unique_visitors,
      add_to_carts = d.add_to_carts + EXCLUDED.add_to_carts, likes = d.likes + EXCLUDED.likes;

  -- Searches: one market a round, the terms of its last day in proportion to
  -- how often they were searched then. These terms are searched
  -- some hundred times for every checkout.
  m := 1 + FLOOR(RANDOM() * 6)::INT;
  SELECT (v_now AT TIME ZONE timezone)::DATE INTO v_day FROM markets WHERE market_code = c_markets[m];
  IF v_new > 0 THEN
    INSERT INTO search_keyword_daily AS d (market_code, search_date, keyword, searches, result_clicks, updated_at)
    SELECT c_markets[m], v_day, y.keyword, y.searches, FLOOR(y.searches * (0.35 + 0.4 * RANDOM()))::INT, v_now
    FROM (
      SELECT k.keyword, FLOOR(0.6 * v_new * 105 * 6 * c_share[m] * k.searches / SUM(k.searches) OVER () * (0.5 + RANDOM()) + RANDOM())::INT AS searches
      FROM search_keyword_daily AS k
      WHERE k.market_code = c_markets[m] AND k.search_date = (SELECT MAX(search_date) FROM search_keyword_daily WHERE market_code = c_markets[m] AND search_date < v_day)
    ) AS y
    WHERE y.searches > 0
    ON CONFLICT (market_code, search_date, keyword) DO UPDATE SET searches = d.searches + EXCLUDED.searches, result_clicks = d.result_clicks + EXCLUDED.result_clicks;
  END IF;

  -- -------------------------------------------------------------- reviews
  -- About a quarter of the lines of completed orders are reviewed. A late
  -- parcel costs stars. A review with photos earns ten coins.
  FOR i IN 1..FLOOR(0.3 * v_new + RANDOM())::INT LOOP
    SELECT it.order_item_id, it.product_id, it.order_id, o.shop_id, o.user_id, o.shipped_at > o.ship_by_at AS was_late INTO r
    FROM (SELECT GREATEST(1, max_item - FLOOR(RANDOM() * LEAST(max_item, 1000 + 130000 * v_scale))::BIGINT) AS order_item_id FROM GENERATE_SERIES(1, 30)) AS x
    JOIN order_items AS it USING (order_item_id)
    JOIN orders AS o USING (order_id)
    WHERE o.status = 'completed' AND NOT EXISTS (SELECT 1 FROM product_reviews AS w WHERE w.order_item_id = it.order_item_id)
    LIMIT 1;
    CONTINUE WHEN NOT FOUND;
    h1 := RANDOM() - CASE WHEN r.was_late THEN 0.17 ELSE 0 END;
    n := CASE WHEN h1 < 0.035 THEN 1 WHEN h1 < 0.075 THEN 2 WHEN h1 < 0.16 THEN 3 WHEN h1 < 0.40 THEN 4 ELSE 5 END;
    v_found := RANDOM() < CASE WHEN n = 5 THEN 0.24 WHEN n <= 2 THEN 0.20 ELSE 0.10 END;
    INSERT INTO product_reviews (order_item_id, product_id, shop_id, user_id, rating, comment, has_media, status, created_at, updated_at)
    VALUES (r.order_item_id, r.product_id, r.shop_id, r.user_id, n,
            CASE WHEN RANDOM() < 0.6 THEN
              (ARRAY[ARRAY['Arrived broken and the seller did not answer.', 'Not the item in the photos. Very disappointed.', 'Fake product, do not buy.'],
                     ARRAY['Quality is poor for the price.', 'Took too long to arrive and the box was dented.', 'Smaller than described.'],
                     ARRAY['It is okay, nothing special.', 'Works, but the packaging could be better.', 'Average quality, fair price.'],
                     ARRAY['Good product, delivery was a bit slow.', 'As described. Happy with it.', 'Good value for money.'],
                     ARRAY['Fast delivery, well packed, exactly as described!', 'Great quality, will order again.', 'Seller was helpful and the item is perfect.']])[n][1 + FLOOR(RANDOM() * 3)::INT] END,
            v_found, CASE WHEN RANDOM() < 0.015 THEN 'hidden' ELSE 'published' END, v_now, v_now);
    UPDATE shops AS s SET rating_average = x.average, rating_count = x.n
    FROM (SELECT ROUND(AVG(rating), 2) AS average, COUNT(*) AS n FROM product_reviews WHERE shop_id = r.shop_id AND status = 'published') AS x WHERE s.shop_id = r.shop_id;
    IF v_found THEN
      INSERT INTO coin_transactions (user_id, transaction_type, coins, order_id, created_at) VALUES (r.user_id, 'earned_review', 10, r.order_id, v_now);
      UPDATE users SET coin_balance = coin_balance + 10 WHERE user_id = r.user_id;
    END IF;
    n_reviews := n_reviews + 1;
  END LOOP;
  -- Shops answer reviews within three days, the larger ones most of them.
  UPDATE product_reviews AS w SET seller_replied_at = v_now
  FROM (
    SELECT p.review_id FROM product_reviews AS p JOIN shops AS s USING (shop_id)
    CROSS JOIN LATERAL (SELECT (HASHINT8(p.review_id * 97 + 51) & 65535) / 65536.0 AS h_reply, (HASHINT8(p.review_id * 97 + 52) & 65535) / 65536.0 AS h_when) AS h
    WHERE p.updated_at > v_now - INTERVAL '80 hours' AND p.seller_replied_at IS NULL AND p.created_at > v_now - INTERVAL '80 hours'
      AND h.h_reply < CASE s.shop_type WHEN 'mall' THEN 0.60 WHEN 'preferred' THEN 0.45 ELSE 0.12 END + CASE WHEN p.rating <= 2 THEN 0.25 ELSE 0 END
      AND p.created_at + INTERVAL '1 hour' * (0.5 + 70 * h.h_when) <= v_now
    LIMIT v_cap
  ) AS x WHERE w.review_id = x.review_id;

  -- ------------------------------------------------------ chats and tickets
  -- Mall and preferred shops answer within minutes, others take their time and leave one chat in eight.
  UPDATE chat_conversations AS c
  SET shop_messages = GREATEST(1, ROUND(c.buyer_messages * (0.6 + 0.8 * RANDOM())))::INT, first_response_seconds = GREATEST(1, EXTRACT(EPOCH FROM v_now - c.started_at))::INT,
      is_auto_replied = RANDOM() < CASE WHEN x.shop_type = 'standard' THEN 0.25 ELSE 0.70 END, last_message_at = v_now
  FROM (
    SELECT t.conversation_id, s.shop_type FROM chat_conversations AS t JOIN shops AS s USING (shop_id)
    CROSS JOIN LATERAL (SELECT (HASHINT8(t.conversation_id * 97 + 61) & 65535) / 65536.0 AS h_answer, (HASHINT8(t.conversation_id * 97 + 62) & 65535) / 65536.0 AS h_a,
                               (HASHINT8(t.conversation_id * 97 + 63) & 65535) / 65536.0 AS h_b, (HASHINT8(t.shop_id * 97 + 64) & 65535) / 65536.0 AS h_shop) AS h
    WHERE t.updated_at > v_now - INTERVAL '2 days' AND t.shop_messages = 0
      AND h.h_answer >= CASE WHEN s.shop_type = 'standard' THEN 0.13 ELSE 0.02 END
      AND t.started_at + INTERVAL '1 second' * CASE s.shop_type WHEN 'mall' THEN 90 WHEN 'preferred' THEN 240 ELSE 2400 END * EXP(2 * (h.h_a + h.h_b + h.h_shop - 1.5)) <= v_now
    LIMIT v_cap
  ) AS x WHERE c.conversation_id = x.conversation_id;

  -- Buyers write to support about 3% of orders, more often about one that went wrong.
  IF RANDOM() < 0.06 * v_new THEN
    SELECT o.* INTO v_o
    FROM (SELECT GREATEST(1, max_order - FLOOR(RANDOM() * LEAST(max_order, 500 + 45000 * v_scale))::BIGINT) AS order_id FROM GENERATE_SERIES(1, 10)) AS x JOIN orders AS o USING (order_id)
    ORDER BY (o.status = 'cancelled' OR o.shipped_at > o.ship_by_at) IS TRUE DESC, RANDOM() LIMIT 1;
    INSERT INTO support_tickets (requester_type, user_id, shop_id, order_id, category, priority, channel, status, created_at, updated_at)
    VALUES ('buyer', v_o.user_id, v_o.shop_id, v_o.order_id,
            CASE WHEN v_o.status = 'cancelled' THEN (ARRAY['refund', 'payment', 'delivery'])[1 + FLOOR(RANDOM() * 3)::INT]
                 ELSE (ARRAY['delivery', 'delivery', 'product', 'payment', 'other'])[1 + FLOOR(RANDOM() * 5)::INT] END,
            (ARRAY['urgent', 'high', 'high', 'low', 'low', 'low', 'normal', 'normal', 'normal', 'normal', 'normal', 'normal', 'normal', 'normal', 'normal', 'normal'])[1 + FLOOR(RANDOM() * 16)::INT],
            (ARRAY['chat', 'chat', 'chat', 'email', 'email', 'phone'])[1 + FLOOR(RANDOM() * 6)::INT], 'open', v_now, v_now);
  END IF;
  UPDATE support_tickets AS t SET first_response_at = v_now, status = CASE WHEN t.ticket_id % 5 < 2 THEN 'pending' ELSE t.status END
  WHERE t.status = 'open' AND t.first_response_at IS NULL
    AND t.created_at + INTERVAL '1 hour' * CASE WHEN t.channel = 'email' THEN 0.5 + 20 * (HASHINT8(t.ticket_id * 97 + 71) & 65535) / 65536.0 ELSE 0.05 END <= v_now;
  UPDATE support_tickets AS t
  SET status = 'resolved', resolved_at = v_now, satisfaction_score = CASE WHEN RANDOM() < 0.45 THEN (ARRAY[1, 2, 3, 4, 4, 5, 5, 5])[1 + FLOOR(RANDOM() * 8)::INT] END
  WHERE t.status IN ('open', 'pending') AND t.first_response_at IS NOT NULL
    AND t.first_response_at + INTERVAL '1 hour' * (0.5 + 140 * POWER((HASHINT8(t.ticket_id * 97 + 72) & 65535) / 65536.0, 3)) <= v_now;

  -- ------------------------------------------------- new users, coins, prices
  -- A new account takes its name and its address from what others in the market have.
  FOR i IN 1..FLOOR(0.16 * v_new + RANDOM())::INT LOOP
    SELECT u.market_code, u.full_name, u.phone, u.signup_platform INTO r
    FROM (SELECT 1 + FLOOR(RANDOM() * max_user)::BIGINT AS user_id FROM GENERATE_SERIES(1, 10)) AS x JOIN users AS u USING (user_id)
    WHERE u.status = 'active' AND u.phone IS NOT NULL LIMIT 1;
    CONTINUE WHEN NOT FOUND;
    SELECT a.line1, a.district, a.city, a.postal_code INTO v_line1, v_district, v_city, v_postal
    FROM (SELECT 1 + FLOOR(RANDOM() * max_user)::BIGINT AS user_id FROM GENERATE_SERIES(1, 80)) AS x JOIN user_addresses AS a USING (user_id) WHERE a.market_code = r.market_code LIMIT 1;
    CONTINUE WHEN NOT FOUND;
    v_id := NEXTVAL(PG_GET_SERIAL_SEQUENCE('users', 'user_id'));
    v_text := LOWER(REPLACE(REPLACE(REPLACE(r.full_name, 'bin ', ''), 'binti ', ''), ' ', '.')) || v_id;
    v_code := LEFT(r.phone, 5) || LPAD(FLOOR(RANDOM() * 1000000000)::BIGINT::TEXT, 9, '0');
    INSERT INTO users (user_id, market_code, username, email, phone, full_name, signup_platform, signup_source, created_at, updated_at)
    VALUES (v_id, r.market_code, v_text, v_text || '@example.com', v_code, r.full_name, r.signup_platform,
            (ARRAY['organic', 'organic', 'organic', 'organic', 'organic', 'paid_ads', 'paid_ads', 'referral', 'referral', 'affiliate'])[1 + FLOOR(RANDOM() * 10)::INT], v_now, v_now);
    INSERT INTO user_addresses (user_id, label, recipient_name, phone, line1, district, city, postal_code, market_code, is_default, created_at, updated_at)
    VALUES (v_id, 'home', r.full_name, v_code, v_line1, v_district, v_city, v_postal, r.market_code, TRUE, v_now, v_now);
    n_users := n_users + 1;
  END LOOP;

  -- A few users check in to the app every day for a coin or two.
  IF RANDOM() < 0.055 * v_new THEN
    SELECT u.user_id INTO v_id FROM (SELECT 1 + FLOOR(RANDOM() * max_user)::BIGINT AS user_id FROM GENERATE_SERIES(1, 5)) AS x JOIN users AS u USING (user_id)
    WHERE u.status = 'active' AND u.created_at < v_before LIMIT 1;
    IF FOUND THEN
      v_coins := 1 + FLOOR(RANDOM() * RANDOM() * 5)::INT;
      INSERT INTO coin_transactions (user_id, transaction_type, coins, created_at) VALUES (v_id, 'earned_check_in', v_coins, v_now);
      UPDATE users SET coin_balance = coin_balance + v_coins WHERE user_id = v_id;
    END IF;
  END IF;

  -- A seller changes a price, by up to a fifth either way.
  IF RANDOM() < 0.03 * v_new THEN
    SELECT v.variant_id, v.price, s.market_code INTO r
    FROM (SELECT 1 + FLOOR(RANDOM() * max_variant)::BIGINT AS variant_id FROM GENERATE_SERIES(1, 10)) AS x
    JOIN product_variants AS v USING (variant_id) JOIN products AS p USING (product_id) JOIN shops AS s USING (shop_id) WHERE p.status = 'active' AND s.status = 'active' LIMIT 1;
    IF FOUND THEN
      m := ARRAY_POSITION(c_markets, r.market_code);
      v_price := GREATEST(c_unit[m], ROUND(r.price * (0.82 + 0.4 * RANDOM())::NUMERIC / c_unit[m]) * c_unit[m]);
      IF v_price <> r.price THEN
        UPDATE product_variants SET price = v_price, original_price = GREATEST(original_price, v_price) WHERE variant_id = r.variant_id;
        INSERT INTO product_price_history (variant_id, old_price, new_price, reason, changed_at)
        VALUES (r.variant_id, r.price, v_price, CASE WHEN RANDOM() < 0.25 THEN 'shop_promotion' ELSE 'seller_update' END, v_now);
      END IF;
    END IF;
  END IF;

  -- Stock is refilled in time for some of the variants that run low.
  FOR r IN
    SELECT DISTINCT l.variant_id, l.fulfilment_centre_id, l.reorder_point
    FROM (SELECT GREATEST(1, max_item - FLOOR(RANDOM() * LEAST(max_item, 1000 + 60000 * v_scale))::BIGINT) AS order_item_id FROM GENERATE_SERIES(1, CEIL(4 * v_new)::INT)) AS x
    JOIN order_items AS it USING (order_item_id) JOIN inventory_levels AS l USING (variant_id)
    WHERE l.quantity_on_hand <= l.reorder_point AND RANDOM() < 0.3
  LOOP
    v_quantity := GREATEST(5, r.reorder_point * 5);
    INSERT INTO inventory_movements (variant_id, fulfilment_centre_id, movement_type, quantity, created_at) VALUES (r.variant_id, r.fulfilment_centre_id, 'restock', v_quantity, v_now);
    UPDATE inventory_levels SET quantity_on_hand = quantity_on_hand + v_quantity WHERE variant_id = r.variant_id;
  END LOOP;

  -- -------------------------------------------------------- live streams
  -- Shops that sell live go on air between seven and half past eight in the evening, for one to three hours.
  UPDATE live_sessions AS l
  SET ended_at = v_now, total_viewers = x.viewers, peak_viewers = (x.viewers * 0.25)::INT, likes = x.viewers * 2, comments = (x.viewers * 0.2)::INT
  FROM (SELECT live_session_id, GREATEST(total_viewers, 20 + (4000 * POWER((HASHINT8(live_session_id * 97 + 81) & 65535) / 65536.0, 3))::INT) AS viewers FROM live_sessions
        WHERE ended_at IS NULL AND started_at + INTERVAL '1 hour' * (1 + 2 * (HASHINT8(live_session_id * 97 + 82) & 65535) / 65536.0) <= v_now) AS x
  WHERE l.live_session_id = x.live_session_id;
  IF RANDOM() < 0.17 * v_scale * v_boost THEN
    SELECT s.shop_id INTO v_id
    FROM (SELECT 1 + FLOOR(RANDOM() * (SELECT MAX(live_session_id) FROM live_sessions))::BIGINT AS live_session_id FROM GENERATE_SERIES(1, 10)) AS x
    JOIN live_sessions AS l USING (live_session_id) JOIN shops AS s USING (shop_id) JOIN markets AS mk USING (market_code)
    WHERE s.status = 'active' AND (v_now AT TIME ZONE mk.timezone)::TIME BETWEEN '19:00' AND '20:30'
      AND NOT EXISTS (SELECT 1 FROM live_sessions AS o WHERE o.shop_id = s.shop_id AND o.started_at > v_now - INTERVAL '20 hours') LIMIT 1;
    IF FOUND THEN
      INSERT INTO live_sessions (shop_id, title, started_at, created_at, updated_at)
      VALUES (v_id, (ARRAY['Live deals tonight', 'New arrivals live', 'Flash sale live', 'Ask us anything', 'Unboxing and deals', 'Weekend live sale'])[1 + FLOOR(RANDOM() * 6)::INT], v_now, v_now, v_now);
    END IF;
  END IF;

  -- ------------------------------------------------------------- payouts
  -- Most shops empty their wallet once a week.
  IF RANDOM() < 0.3 * v_scale * v_boost THEN
    SELECT s.shop_id, s.market_code, s.wallet_balance INTO r
    FROM (SELECT 1 + FLOOR(RANDOM() * max_shop)::BIGINT AS shop_id FROM GENERATE_SERIES(1, 5)) AS x JOIN shops AS s USING (shop_id)
    WHERE s.wallet_balance > 0 AND s.status <> 'suspended' AND s.shop_id % 33 <> 0
      AND NOT EXISTS (SELECT 1 FROM shop_withdrawals AS d WHERE d.shop_id = s.shop_id AND (d.requested_at > v_now - INTERVAL '156 hours' OR d.status = 'processing')) LIMIT 1;
    IF FOUND THEN
      SELECT bank_name INTO v_text FROM shop_withdrawals WHERE shop_id = r.shop_id ORDER BY withdrawal_id DESC LIMIT 1;
      IF v_text IS NULL THEN v_text := (ARRAY['Bank Central Asia', 'Vietcombank', 'Kasikornbank', 'BDO Unibank', 'Maybank', 'DBS Bank'])[ARRAY_POSITION(c_markets, r.market_code)]; END IF;
      INSERT INTO shop_withdrawals (shop_id, amount, bank_name, status, requested_at, updated_at) VALUES (r.shop_id, r.wallet_balance, v_text, 'processing', v_now, v_now) RETURNING withdrawal_id INTO v_id;
      INSERT INTO shop_wallet_transactions (shop_id, transaction_type, amount, withdrawal_id, created_at) VALUES (r.shop_id, 'withdrawal', -r.wallet_balance, v_id, v_now);
      UPDATE shops SET wallet_balance = 0 WHERE shop_id = r.shop_id;
    END IF;
  END IF;

  -- =========================================================== housekeeping
  -- What a platform does on the side. Exchange rates are looked at every
  -- round, because no order may lack one; the rest about every five minutes.
  INSERT INTO exchange_rates (currency_code, rate_date, usd_rate)
  SELECT x.currency_code, d::DATE, (x.usd_rate * EXP(0.0025 * (RANDOM() + RANDOM() + RANDOM() - 1.5) * 2)::NUMERIC)::NUMERIC(18, 10)
  FROM (SELECT DISTINCT ON (currency_code) currency_code, rate_date, usd_rate FROM exchange_rates ORDER BY currency_code, rate_date DESC) AS x
  CROSS JOIN LATERAL GENERATE_SERIES(x.rate_date + 1, (v_now AT TIME ZONE 'Asia/Manila')::DATE, INTERVAL '1 day') AS d
  ON CONFLICT DO NOTHING;

  IF RANDOM() < 0.05 * GREATEST(1, v_boost) THEN
    v_extra := v_extra || ', housekeeping';
    -- Above a boost of 20 this runs every round; only what is beyond that makes it busier.
    v_boost := GREATEST(1, 0.05 * v_boost);
    -- Money: refunds and payouts arrive after a day or two; one payout in a hundred comes back.
    UPDATE refunds SET status = 'completed' WHERE refund_id > (SELECT MAX(refund_id) FROM refunds) - 20000 AND status = 'pending' AND created_at < v_now - INTERVAL '1 hour' * (12 + refund_id % 48);
    FOR r IN SELECT withdrawal_id, shop_id, amount FROM shop_withdrawals
             WHERE status = 'processing' AND updated_at > v_now - INTERVAL '60 days' AND requested_at < v_now - INTERVAL '1 hour' * (4 + withdrawal_id % 44) LIMIT 500 LOOP
      v_found := RANDOM() < 0.01;
      UPDATE shop_withdrawals SET status = CASE WHEN v_found THEN 'failed' ELSE 'completed' END, completed_at = CASE WHEN NOT v_found THEN v_now END WHERE withdrawal_id = r.withdrawal_id;
      IF v_found THEN
        INSERT INTO shop_wallet_transactions (shop_id, transaction_type, amount, created_at) VALUES (r.shop_id, 'adjustment', r.amount, v_now);
        UPDATE shops SET wallet_balance = wallet_balance + r.amount WHERE shop_id = r.shop_id;
      END IF;
    END LOOP;
    UPDATE affiliate_conversions SET status = 'paid'
    WHERE affiliate_conversion_id IN (SELECT affiliate_conversion_id FROM affiliate_conversions
                                      WHERE status = 'approved' AND updated_at BETWEEN v_now - INTERVAL '90 days' AND v_now - INTERVAL '30 days' LIMIT 500);
    UPDATE support_tickets SET status = 'closed' WHERE status = 'resolved' AND updated_at BETWEEN v_now - INTERVAL '60 days' AND v_now - INTERVAL '7 days';

    -- Carts: abandoned after a week without activity, deleted with their items after thirty days.
    UPDATE carts SET status = 'abandoned' WHERE cart_id IN (SELECT cart_id FROM carts WHERE status = 'active' AND updated_at < v_now - INTERVAL '7 days' LIMIT 1000);
    DELETE FROM carts WHERE cart_id IN (SELECT cart_id FROM carts WHERE status <> 'active' AND updated_at < v_now - INTERVAL '30 days' ORDER BY cart_id LIMIT 500);

    -- Vouchers that ran out, and claims with them.
    UPDATE voucher_claims SET status = 'expired'
    WHERE voucher_claim_id IN (SELECT c.voucher_claim_id FROM voucher_claims AS c JOIN vouchers AS v USING (voucher_id) WHERE c.status = 'claimed' AND v.ends_at <= v_now LIMIT 1000);

    -- The platform's sales are announced a month ahead, by the rules of the
    -- seeded calendar (12-calendar.sql): double days, the 15th and the last
    -- three days of the month, a brand day a month, and a flash sale every other Wednesday.
    INSERT INTO platform_campaigns (market_code, name, campaign_type, starts_at, ends_at, created_at)
    SELECT y.market_code,
           CASE y.campaign_type
             WHEN 'double_day' THEN y.mm || '.' || y.dd || ' ' || (ARRAY['New Year Sale', 'Fashion Sale', 'Mega Shopping Sale', 'Home Sale', 'Brands Festival', 'Mid-Year Sale', 'Summer Sale',
                                                                        'National Sale', 'Super Shopping Day', 'Brands Festival', 'Big Sale', 'Birthday Sale'])[y.mm]
             WHEN 'payday' THEN CASE WHEN y.dd = 15 THEN 'Mid-Month Sale ' ELSE 'Payday Sale ' END || TO_CHAR(y.day, 'Mon YYYY')
             WHEN 'brand_day' THEN 'Super Brand Day ' || TO_CHAR(y.day, 'Mon YYYY') ELSE 'Wednesday Flash Sale ' || TO_CHAR(y.day, 'DD Mon') END,
           y.campaign_type, y.day AT TIME ZONE y.timezone, (y.day + CASE WHEN y.campaign_type = 'payday' AND y.dd <> 15 THEN INTERVAL '3 days' ELSE INTERVAL '1 day' END) AT TIME ZONE y.timezone, v_now
    FROM (
      SELECT x.*, CASE WHEN x.mm = x.dd THEN 'double_day' WHEN x.dd = 15 OR x.days_left = 2 THEN 'payday' WHEN x.days_left < 2 THEN NULL
                       WHEN x.dd = 18 + (x.mm * 3 + ASCII(x.market_code)) % 5 THEN 'brand_day'
                       WHEN EXTRACT(DOW FROM x.day) = 3 AND x.dd BETWEEN 2 AND 24 AND x.dd NOT BETWEEN x.mm - 1 AND x.mm + 1 AND (x.dd / 7 + x.mm + ASCII(x.market_code)) % 2 = 0 THEN 'flash_sale' END AS campaign_type
      FROM (
        SELECT mk.market_code, mk.timezone, d AS day, EXTRACT(MONTH FROM d)::INT AS mm, EXTRACT(DAY FROM d)::INT AS dd,
               EXTRACT(DAY FROM DATE_TRUNC('month', d) + INTERVAL '1 month' - INTERVAL '1 day')::INT - EXTRACT(DAY FROM d)::INT AS days_left
        FROM markets AS mk CROSS JOIN LATERAL GENERATE_SERIES(DATE_TRUNC('day', v_now AT TIME ZONE mk.timezone) + INTERVAL '1 day', DATE_TRUNC('day', v_now AT TIME ZONE mk.timezone) + INTERVAL '30 days', INTERVAL '1 day') AS d
      ) AS x
    ) AS y
    WHERE y.campaign_type IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM platform_campaigns AS k WHERE k.market_code = y.market_code AND k.starts_at = y.day AT TIME ZONE y.timezone)
    ORDER BY y.day, y.market_code;
    -- Offers waiting for a sale that is about to start are decided.
    UPDATE campaign_products SET status = CASE WHEN campaign_product_id % 5 = 0 THEN 'rejected' ELSE 'approved' END
    WHERE status = 'pending' AND campaign_id IN (SELECT campaign_id FROM platform_campaigns WHERE starts_at BETWEEN v_now - INTERVAL '60 days' AND v_now + INTERVAL '36 hours');

    -- The platform's vouchers: four a month, two more for a double day, and two for free delivery a week.
    INSERT INTO vouchers (market_code, issuer_type, code, voucher_type, discount_value, max_discount_amount, min_spend, total_quantity, starts_at, ends_at, created_at, updated_at)
    SELECT x.market_code, 'platform', x.code, x.voucher_type,
           CASE WHEN x.voucher_type = 'percentage' THEN x.value ELSE GREATEST(x.unit, ROUND(x.value / x.usd / x.unit) * x.unit) END,
           CASE WHEN x.voucher_type = 'percentage' THEN GREATEST(x.unit, ROUND(x.cap / x.usd / x.unit) * x.unit) END,
           GREATEST(x.unit, ROUND(x.min_usd / x.usd / x.unit) * x.unit), GREATEST(1000, CEIL(20000 * v_scale))::INT, x.starts_at, x.ends_at, v_now, v_now
    FROM (
      SELECT mk.market_code, UPPER(mk.market_code || TO_CHAR(d.month, 'MONYY')) || '-' || t.code AS code, t.voucher_type, t.value, t.cap, t.min_usd,
             d.month AT TIME ZONE mk.timezone AS starts_at, (d.month + INTERVAL '1 month') AT TIME ZONE mk.timezone AS ends_at,
             c_usd[ARRAY_POSITION(c_markets, mk.market_code)] AS usd, c_unit[ARRAY_POSITION(c_markets, mk.market_code)] AS unit
      FROM markets AS mk
      CROSS JOIN LATERAL (SELECT DISTINCT DATE_TRUNC('month', v_now AT TIME ZONE mk.timezone + g * INTERVAL '5 days') AS month FROM GENERATE_SERIES(0, 1) AS g) AS d
      CROSS JOIN (VALUES ('SAVE1', 'fixed_amount', 1.0, NULL::NUMERIC, 8.0), ('SAVE3', 'fixed_amount', 3.0, NULL, 25.0),
                         ('8OFF', 'percentage', 8, 2.0, 5.0), ('12OFF', 'percentage', 12, 5.0, 20.0)) AS t(code, voucher_type, value, cap, min_usd)
      UNION ALL
      SELECT k.market_code, k.market_code || TO_CHAR(k.starts_at AT TIME ZONE mk.timezone, 'MMDDYY') || '-' || t.code, t.voucher_type, t.value, t.cap, t.min_usd, k.starts_at, k.ends_at,
             c_usd[ARRAY_POSITION(c_markets, k.market_code)], c_unit[ARRAY_POSITION(c_markets, k.market_code)]
      FROM platform_campaigns AS k JOIN markets AS mk USING (market_code)
      CROSS JOIN (VALUES ('MEGA2', 'fixed_amount', 2.0, NULL::NUMERIC, 12.0), ('MEGA15', 'percentage', 15, 4.0, 10.0)) AS t(code, voucher_type, value, cap, min_usd)
      WHERE k.campaign_type = 'double_day' AND k.ends_at > v_now
      UNION ALL
      SELECT w.market_code, w.market_code || 'SHIP' || TO_CHAR(w.starts_at AT TIME ZONE w.timezone, 'MMDDYY') || '-' || t.tier, 'free_shipping',
             t.value * c_ship[ARRAY_POSITION(c_markets, w.market_code)] * c_usd[ARRAY_POSITION(c_markets, w.market_code)], NULL, t.min_usd, w.starts_at, w.starts_at + INTERVAL '7 days',
             c_usd[ARRAY_POSITION(c_markets, w.market_code)], c_unit[ARRAY_POSITION(c_markets, w.market_code)]
      FROM (
        SELECT mk.market_code, mk.timezone, GREATEST(MAX(v.ends_at), DATE_TRUNC('day', v_now AT TIME ZONE mk.timezone) AT TIME ZONE mk.timezone) AS starts_at
        FROM markets AS mk JOIN vouchers AS v ON v.market_code = mk.market_code AND v.voucher_type = 'free_shipping'
        GROUP BY mk.market_code, mk.timezone HAVING MAX(v.ends_at) < v_now + INTERVAL '2 days'
      ) AS w
      CROSS JOIN (VALUES (1, 1.0, 3.0), (2, 2.5, 12.0)) AS t(tier, value, min_usd)
    ) AS x
    ON CONFLICT (code) DO NOTHING;
    -- A shop whose voucher has run out issues it again, for two months.
    INSERT INTO vouchers (market_code, issuer_type, shop_id, code, voucher_type, discount_value, max_discount_amount, min_spend, total_quantity, starts_at, ends_at, created_at, updated_at)
    SELECT v.market_code, 'shop', v.shop_id, 'SHOP' || v.shop_id || '-' || TO_CHAR(v_now AT TIME ZONE 'UTC', 'YYMMDD'), v.voucher_type, v.discount_value, v.max_discount_amount, v.min_spend, v.total_quantity,
           v_now, v_now + INTERVAL '61 days', v_now, v_now
    FROM (SELECT DISTINCT ON (shop_id) * FROM vouchers WHERE shop_id IS NOT NULL ORDER BY shop_id, ends_at DESC) AS v JOIN shops AS s USING (shop_id)
    WHERE v.ends_at <= v_now AND s.status = 'active' LIMIT 200
    ON CONFLICT (code) DO NOTHING;

    -- Shop promotions start and end on time. Now and then a shop plans an old one again.
    UPDATE shop_promotions SET status = CASE WHEN ends_at <= v_now THEN 'ended' ELSE 'ongoing' END
    WHERE (status = 'upcoming' AND starts_at <= v_now) OR (status = 'ongoing' AND ends_at <= v_now);
    IF RANDOM() < 0.1 * v_scale * v_boost THEN
      SELECT sp.shop_promotion_id, sp.shop_id, sp.promotion_type, sp.name INTO r
      FROM (SELECT 1 + FLOOR(RANDOM() * (SELECT MAX(shop_promotion_id) FROM shop_promotions))::BIGINT AS shop_promotion_id FROM GENERATE_SERIES(1, 20)) AS x
      JOIN shop_promotions AS sp USING (shop_promotion_id) JOIN shops AS s USING (shop_id)
      WHERE s.status = 'active' AND sp.status = 'ended' AND NOT EXISTS (SELECT 1 FROM shop_promotions AS o WHERE o.shop_id = sp.shop_id AND o.status IN ('upcoming', 'ongoing')) LIMIT 1;
      IF FOUND THEN
        v_due := v_now + INTERVAL '1 hour' * (4 + 68 * RANDOM());
        INSERT INTO shop_promotions (shop_id, promotion_type, name, starts_at, ends_at, status, created_at, updated_at)
        VALUES (r.shop_id, r.promotion_type, REGEXP_REPLACE(r.name, ' [0-9]{2} [A-Z][a-z]{2}$', '') || ' ' || TO_CHAR(v_due, 'DD Mon'), v_due, v_due + INTERVAL '1 hour' * 24 * (5 + 16 * RANDOM()), 'upcoming', v_now, v_now)
        RETURNING shop_promotion_id INTO v_id;
        h1 := 0.05 + 0.25 * RANDOM();
        INSERT INTO shop_promotion_items (shop_promotion_id, variant_id, promotion_price, purchase_limit, created_at)
        SELECT v_id, y.variant_id, y.promotion_price, y.purchase_limit, v_now
        FROM (
          SELECT pi.variant_id, pi.purchase_limit, v.price, GREATEST(z.unit, ROUND(v.price * (1 - h1)::NUMERIC / z.unit) * z.unit) AS promotion_price
          FROM shop_promotion_items AS pi JOIN product_variants AS v USING (variant_id) JOIN products AS p USING (product_id) JOIN shops AS s USING (shop_id)
          CROSS JOIN LATERAL (SELECT c_unit[ARRAY_POSITION(c_markets, s.market_code)] AS unit) AS z
          WHERE pi.shop_promotion_id = r.shop_promotion_id AND p.status = 'active'
        ) AS y WHERE y.promotion_price < y.price;
      END IF;
    END IF;

    -- A user opens a shop, about four times a day.
    IF RANDOM() < 0.0125 * v_scale * v_boost THEN
      SELECT u.user_id, u.market_code INTO r FROM (SELECT 1 + FLOOR(RANDOM() * max_user)::BIGINT AS user_id FROM GENERATE_SERIES(1, 10)) AS x JOIN users AS u USING (user_id)
      WHERE u.status = 'active' AND NOT u.is_seller AND u.created_at < v_now - INTERVAL '1 day' LIMIT 1;
      IF FOUND THEN
        SELECT REGEXP_REPLACE(shop_name, ' [0-9]+$', '') INTO v_text FROM shops WHERE market_code = r.market_code AND shop_type = 'standard' AND NOT is_cross_border ORDER BY RANDOM() LIMIT 1;
        v_id := NEXTVAL(PG_GET_SERIAL_SEQUENCE('shops', 'shop_id'));
        INSERT INTO shops (shop_id, owner_user_id, market_code, shop_name, ships_from_country, in_free_shipping_programme, in_cashback_programme, joined_at, created_at, updated_at)
        VALUES (v_id, r.user_id, r.market_code, v_text || ' ' || v_id, r.market_code, RANDOM() < 0.4, RANDOM() < 0.1, v_now, v_now, v_now);
        INSERT INTO shop_status_history (shop_id, from_status, to_status, changed_by, changed_at) VALUES (v_id, NULL, 'pending_review', 'seller', v_now);
        INSERT INTO shop_staff (shop_id, user_id, role, created_at, updated_at) VALUES (v_id, r.user_id, 'owner', v_now, v_now);
        UPDATE users SET is_seller = TRUE WHERE user_id = r.user_id;
      END IF;
    END IF;
    -- The platform verifies a new shop within four days, and reviews a listing within two.
    FOR r IN SELECT shop_id FROM shops WHERE status = 'pending_review' AND joined_at < v_now - INTERVAL '1 hour' * (12 + 84 * (HASHINT8(shop_id * 97 + 91) & 65535) / 65536.0) LIMIT 20 LOOP
      UPDATE shops SET status = 'active' WHERE shop_id = r.shop_id;
      INSERT INTO shop_status_history (shop_id, from_status, to_status, reason, changed_by, changed_at) VALUES (r.shop_id, 'pending_review', 'active', 'documents_verified', 'platform_staff', v_now);
    END LOOP;
    FOR r IN SELECT p.product_id FROM products AS p JOIN shops AS s USING (shop_id)
             WHERE p.status = 'pending_review' AND s.status = 'active' AND p.created_at < v_now - INTERVAL '1 hour' * (2 + 46 * (HASHINT8(p.product_id * 97 + 92) & 65535) / 65536.0) LIMIT 50 LOOP
      UPDATE products SET status = 'active', listed_at = v_now WHERE product_id = r.product_id;
      INSERT INTO product_status_history (product_id, from_status, to_status, reason, changed_by, changed_at)
      VALUES (r.product_id, 'pending_review', 'active', 'review_passed', CASE WHEN r.product_id % 10 < 7 THEN 'platform_staff' ELSE 'system' END, v_now);
    END LOOP;
    -- Sellers add listings, newly opened shops above all. A listing is modelled on one that sells in the same market.
    FOR i IN 1..FLOOR(0.5 * v_scale * v_boost + RANDOM())::INT LOOP
      SELECT s.shop_id, s.market_code, s.fulfilment_type INTO r
      FROM (SELECT CASE WHEN RANDOM() < 0.5 THEN max_shop - FLOOR(RANDOM() * LEAST(max_shop, 50))::BIGINT ELSE 1 + FLOOR(RANDOM() * max_shop)::BIGINT END AS shop_id FROM GENERATE_SERIES(1, 10)) AS x
      JOIN shops AS s USING (shop_id) WHERE s.status = 'active' AND s.shop_type <> 'mall' LIMIT 1;
      CONTINUE WHEN NOT FOUND;
      SELECT p.product_id INTO v_product
      FROM (SELECT GREATEST(1, max_item - FLOOR(RANDOM() * LEAST(max_item, 5000 + 600000 * v_scale))::BIGINT) AS order_item_id FROM GENERATE_SERIES(1, 80)) AS x
      JOIN order_items AS it USING (order_item_id) JOIN products AS p USING (product_id) JOIN shops AS s USING (shop_id) WHERE s.market_code = r.market_code LIMIT 1;
      CONTINUE WHEN NOT FOUND;
      v_centre := NULL;
      IF r.fulfilment_type = 'platform' THEN
        SELECT fulfilment_centre_id INTO v_centre FROM fulfilment_centres WHERE market_code = r.market_code AND is_active ORDER BY fulfilment_centre_id LIMIT 1;
      END IF;
      m := ARRAY_POSITION(c_markets, r.market_code);
      v_id := NEXTVAL(PG_GET_SERIAL_SEQUENCE('products', 'product_id'));
      INSERT INTO products (product_id, shop_id, category_id, brand_id, title, status, days_to_ship, is_pre_order, weight_grams, created_at, updated_at)
      SELECT v_id, r.shop_id, category_id, brand_id, REGEXP_REPLACE(title, ' [A-Z][0-9]+$', '') || ' ' || CHR(65 + (v_id % 26)::INT) || 100 + (v_id * 7) % 900, 'pending_review', days_to_ship, is_pre_order, weight_grams, v_now, v_now
      FROM products WHERE product_id = v_product;
      INSERT INTO product_status_history (product_id, from_status, to_status, changed_by, changed_at) VALUES (v_id, NULL, 'pending_review', 'seller', v_now);
      h1 := 0.85 + 0.3 * RANDOM();
      n := 0;
      FOR r2 IN SELECT variant_name, price, original_price FROM product_variants WHERE product_id = v_product ORDER BY variant_id LOOP
        n := n + 1;
        v_price := GREATEST(c_unit[m], ROUND(r2.price * h1::NUMERIC / c_unit[m]) * c_unit[m]);
        v_quantity := 5 + FLOOR(145 * POWER(RANDOM(), 2))::INT;
        INSERT INTO product_variants (product_id, sku, variant_name, original_price, price, created_at, updated_at)
        VALUES (v_id, 'NEW-' || r.shop_id || '-' || v_id || '-' || n, r2.variant_name, GREATEST(v_price, r2.original_price), v_price, v_now, v_now) RETURNING variant_id INTO v_variant;
        INSERT INTO product_price_history (variant_id, old_price, new_price, reason, changed_at) VALUES (v_variant, NULL, v_price, 'initial', v_now);
        INSERT INTO inventory_movements (variant_id, fulfilment_centre_id, movement_type, quantity, created_at) VALUES (v_variant, v_centre, 'restock', v_quantity, v_now);
        INSERT INTO inventory_levels (variant_id, fulfilment_centre_id, quantity_on_hand, reorder_point, updated_at) VALUES (v_variant, v_centre, v_quantity, 2, v_now);
      END LOOP;
    END LOOP;
  END IF;

  RAISE NOTICE '% checkouts (% orders), % carts, % ad clicks, % reviews, % new users | % paid, % unpaid expired, % shipped, % parcel scans, % delivered, % completed, % cancelled, % return steps%',
    n_checkouts, n_orders, n_carts, n_clicks, n_reviews, n_users, n_paid, n_expired, n_shipped, n_scans, n_delivered, n_completed, n_cancelled, n_returns, v_extra;
END $$;
