-- What became of each order: payment, cancellation, shipping, delivery,
-- return and completion, as working tables.
--
-- Every step gets a planned time first (the *_raw columns). The random
-- numbers are drawn in a subquery: a WITH query that calls random() is written
-- out in full before it is read. A step whose time
-- falls after "now" has not happened yet, which is what leaves the orders of
-- the last days unpaid, waiting to ship or on their way.

-- This session shares the machine with three lighter ones.
SET work_mem = '256MB';

CREATE UNLOGGED TABLE seed.orders AS
WITH packed AS (
  SELECT b.*,
         -- The seller's clock starts when the order is paid, or at once for cash on delivery.
         CASE WHEN b.is_cod THEN b.ordered_at WHEN NOT b.never_paid THEN b.paid_raw END AS start_raw,
         -- Before shipping, 1.0% of prepaid and 1.3% of cash-on-delivery orders are cancelled by the buyer,
         -- 0.7% by the seller for lack of stock, and 0.2% are never shipped and cancelled by the system.
         CASE WHEN b.u_cancel < CASE WHEN b.is_cod THEN 0.013 ELSE 0.010 END THEN 'buyer'
              WHEN b.u_cancel < 0.020 THEN 'seller' WHEN b.u_cancel < 0.022 THEN 'not_shipped' END AS cancel_kind,
         -- Days until the carrier has the parcel. A fulfilment centre ships within a day; a seller usually
         -- within days_to_ship, and a share of orders that depends on the shop goes out late.
         CASE WHEN b.fulfilment_centre_id IS NOT NULL THEN 0.2 + 0.75 * b.u_handle
              WHEN b.u_late < b.late_rate THEN b.order_days_to_ship * (1.04 + 1.2 * b.u_handle)
              ELSE b.order_days_to_ship * (0.15 + 0.8 * POWER(b.u_handle, 1.3)) END AS handling_days,
         -- Days on the road: usually near the service's faster promise; one parcel in sixteen takes up to four days more.
         CASE WHEN b.service_level = 'same_day' THEN 0.12 + 0.6 * b.u_transit
              ELSE b.min_days + 0.4 + (b.max_days - b.min_days) * POWER(b.u_transit, 1.6) END
           + CASE WHEN b.u_slow < 0.06 AND b.service_level <> 'same_day' THEN 1 + 3 * b.u_transit ELSE 0 END AS transit_days
  FROM (
    SELECT o.order_id, o.checkout_id, o.user_id, o.shop_id, o.market_code, o.day_no, o.month_no, o.ordered_at, o.is_cod, o.live_session_id, o.drawn_source,
           o.payment_method_id, o.fee_rate, o.u_address, o.never_paid, o.paid_raw, o.expires_raw,
           i.items_amount, i.order_days_to_ship, i.order_weight_grams, i.order_lines, i.order_units, i.order_in_campaign,
           s.shop_type, s.fulfilment_centre_id, s.is_cross_border, s.in_free_shipping_programme, s.in_cashback_programme, s.has_vouchers,
           s.late_rate, s.city AS shop_city, m.confirm_days, m.cod_refusal, m.ship_usd, m.usd_rate, m.unit, p.seeded_at, p.n_users,
           COALESCE(xb.logistics_channel_id, cs.logistics_channel_id) AS logistics_channel_id,
           COALESCE(xb.service_level, cs.service_level) AS service_level,
           COALESCE(xb.min_days, cs.min_days) AS min_days, COALESCE(xb.max_days, cs.max_days) AS max_days,
           u.*
    FROM seed.orders_placed AS o
    JOIN seed.order_goods AS i USING (order_id)
    JOIN seed.shops AS s ON s.shop_id = o.shop_id
    JOIN seed.markets AS m ON m.market_code = o.market_code
    CROSS JOIN seed.params AS p
    CROSS JOIN LATERAL (
      SELECT RANDOM() AS u_channel, RANDOM() AS u_cancel, RANDOM() AS u_cancel_when, RANDOM() AS u_late, RANDOM() AS u_handle, RANDOM() AS u_label,
             RANDOM() AS u_transit, RANDOM() AS u_slow, RANDOM() AS u_attempt, RANDOM() AS u_retry, RANDOM() AS u_back, RANDOM() AS u_lost,
             RANDOM() AS u_return, RANDOM() AS u_confirm, RANDOM() AS u_confirm_when, RANDOM() AS u_ret_when, RANDOM() AS u_ret_path,
             RANDOM() AS u_ret_time, RANDOM() AS u_ret_full, RANDOM() AS u_ret_type, RANDOM() AS u_ret_reason, RANDOM() AS u_reason
      WHERE o.order_id > 0
    ) AS u
    JOIN (SELECT DISTINCT market_code, is_cod, n_slots FROM seed.channel_slots) AS cn ON cn.market_code = o.market_code AND cn.is_cod = o.is_cod
    -- A cross-border shop always uses the market's cross-border service; other parcels the service the buyer picked.
    LEFT JOIN seed.channels AS xb ON s.is_cross_border AND xb.market_code = o.market_code AND xb.service_level = 'cross_border'
    LEFT JOIN seed.channel_slots AS cs ON NOT s.is_cross_border AND cs.market_code = o.market_code AND cs.is_cod = o.is_cod AND cs.slot = FLOOR(u.u_channel * cn.n_slots)::INT
  ) AS b
), planned AS (
  SELECT k.*,
         k.start_raw + INTERVAL '24 hours' * k.order_days_to_ship AS ship_by_raw,
         CASE k.cancel_kind WHEN 'buyer' THEN k.start_raw + INTERVAL '24 hours' * k.handling_days * 0.9 * k.u_cancel_when
                            WHEN 'seller' THEN k.start_raw + INTERVAL '24 hours' * k.handling_days * (0.3 + 0.6 * k.u_cancel_when)
                            WHEN 'not_shipped' THEN k.start_raw + INTERVAL '24 hours' * (k.order_days_to_ship + 1 + k.u_cancel_when) END AS precancel_raw,
         CASE WHEN k.cancel_kind IS NULL THEN k.start_raw + INTERVAL '24 hours' * k.handling_days END AS shipped_raw,
         -- A parcel in 800 is lost. Of cash-on-delivery parcels, the market's share is refused at the door; a
         -- prepaid parcel in 300 cannot be delivered either. Some parcels need a second attempt.
         k.u_lost < 0.00125 AS is_lost,
         k.u_attempt < CASE WHEN k.is_cod THEN k.cod_refusal ELSE 0.0033 END AS is_refused,
         k.u_attempt < CASE WHEN k.is_cod THEN k.cod_refusal ELSE 0.0033 END + 0.025 AS first_attempt_fails
  FROM packed AS k
), attempted AS (
  SELECT pl.*,
         CASE WHEN NOT pl.is_lost THEN pl.shipped_raw + INTERVAL '24 hours' * pl.transit_days END AS attempt1_raw,
         -- A refused parcel is offered a second time four times in ten.
         CASE WHEN NOT pl.is_lost AND pl.first_attempt_fails AND (NOT pl.is_refused OR pl.u_retry < 0.4)
              THEN pl.shipped_raw + INTERVAL '24 hours' * (pl.transit_days + 0.8 + 0.5 * pl.u_retry) END AS attempt2_raw,
         CASE WHEN pl.is_lost THEN pl.shipped_raw + INTERVAL '24 hours' * (pl.transit_days + 5 + 5 * pl.u_back) END AS lost_raw
  FROM planned AS pl
), outcome AS (
  SELECT a.*,
         CASE WHEN a.is_lost OR a.is_refused THEN NULL WHEN a.first_attempt_fails THEN a.attempt2_raw ELSE a.attempt1_raw END AS delivered_raw,
         CASE WHEN a.is_refused AND NOT a.is_lost THEN COALESCE(a.attempt2_raw, a.attempt1_raw) END AS failed_raw
  FROM attempted AS a
), returned AS (
  SELECT oc.*,
         oc.failed_raw + INTERVAL '24 hours' * (0.5 + oc.u_back) AS returning_raw,
         oc.failed_raw + INTERVAL '24 hours' * (0.5 + oc.u_back + oc.transit_days * (0.6 + 0.4 * oc.u_back)) AS returned_raw,
         -- 3% of delivered orders get a return request within the days the buyer has to confirm; cross-border goods more often.
         oc.delivered_raw IS NOT NULL AND oc.u_return < CASE WHEN oc.is_cross_border THEN 0.045 ELSE 0.029 END AS has_return,
         oc.delivered_raw + INTERVAL '24 hours' * oc.confirm_days * (0.02 + 0.93 * oc.u_ret_when) AS ret_requested_raw,
         -- A fifth are disputed by the seller and decided by the platform; of the others the buyer withdraws one in ten.
         oc.u_ret_path < 0.20 AS ret_disputed,
         CASE WHEN oc.u_ret_path < 0.09 THEN 'rejected' WHEN oc.u_ret_path < 0.20 THEN 'refunded' WHEN oc.u_ret_path < 0.28 THEN 'cancelled' ELSE 'refunded' END AS ret_outcome,
         CASE WHEN oc.u_ret_type < 0.4 THEN 'refund_only' ELSE 'return_and_refund' END AS ret_type,
         -- Everything goes back when the order was a single unit, and six times in ten otherwise.
         oc.order_units = 1 OR oc.u_ret_full < 0.6 AS ret_full
  FROM outcome AS oc
), resolved AS (
  SELECT r.*,
         -- The seller answers within three days. Then: a withdrawn request ends; a refund without goods is paid
         -- within a day; goods take three to eight days to come back; a dispute takes the platform two to six days.
         r.ret_requested_raw + INTERVAL '24 hours' * (0.3 + 2.7 * r.u_ret_time) AS ret_answered_raw,
         r.ret_requested_raw + INTERVAL '24 hours' * (0.3 + 2.7 * r.u_ret_time) + INTERVAL '24 hours' *
           CASE WHEN r.ret_outcome = 'cancelled' THEN 0
                WHEN r.ret_disputed THEN 2 + 4 * r.u_ret_full
                WHEN r.ret_type = 'refund_only' THEN 0.1 + 0.9 * r.u_ret_full
                ELSE 3 + 5 * r.u_ret_full END AS ret_resolved_raw
  FROM returned AS r
), finished AS (
  SELECT r.*,
         CASE WHEN r.has_return AND r.ret_outcome = 'refunded' AND r.ret_full THEN NULL
              -- An order with a return request completes once the request is settled.
              WHEN r.has_return THEN r.ret_resolved_raw + INTERVAL '1 hour' * (0.1 + 11 * r.u_confirm_when)
              -- Otherwise the buyer confirms receipt six times in ten, or the confirmation period runs out.
              WHEN r.u_confirm < 0.6 THEN r.delivered_raw + INTERVAL '24 hours' * r.confirm_days * POWER(r.u_confirm_when, 1.5) * 0.98
              ELSE r.delivered_raw + INTERVAL '24 hours' * r.confirm_days END AS completed_raw,
         -- The ways an order ends cancelled, with the moment each would happen.
         CASE WHEN r.never_paid THEN r.expires_raw
              WHEN r.precancel_raw IS NOT NULL THEN r.precancel_raw
              WHEN r.is_lost THEN r.lost_raw
              WHEN r.failed_raw IS NOT NULL THEN r.failed_raw
              WHEN r.has_return AND r.ret_outcome = 'refunded' AND r.ret_full THEN r.ret_resolved_raw END AS cancelled_raw
  FROM resolved AS r
)
SELECT f.order_id, f.checkout_id, f.user_id, f.shop_id, f.market_code, f.day_no, f.month_no, f.ordered_at, f.is_cod, f.live_session_id, f.drawn_source,
       f.payment_method_id, f.fee_rate, f.logistics_channel_id, f.service_level,
       -- Three users in ten have a second address (see 45-users.sql) and send a third of their orders there.
       CASE WHEN f.user_id % 10 < 3 AND f.u_address < 0.35 THEN f.n_users + (f.user_id / 10) * 3 + f.user_id % 10 + 1 ELSE f.user_id END AS shipping_address_id,
       f.items_amount, f.order_days_to_ship, f.order_weight_grams, f.order_lines, f.order_units, f.order_in_campaign,
       f.shop_type, f.fulfilment_centre_id, f.is_cross_border, f.in_free_shipping_programme, f.in_cashback_programme, f.has_vouchers, f.shop_city,
       CASE WHEN x.cancelled_at IS NOT NULL THEN 'cancelled' WHEN x.completed_at IS NOT NULL THEN 'completed'
            WHEN x.delivered_at IS NOT NULL THEN 'delivered' WHEN x.shipped_at IS NOT NULL THEN 'shipped'
            WHEN x.started_at IS NOT NULL THEN 'to_ship' ELSE 'unpaid' END AS status,
       CASE WHEN x.cancelled_at IS NULL THEN NULL
            WHEN f.never_paid THEN 'payment_timeout'
            WHEN f.cancel_kind = 'buyer' THEN (ARRAY['changed_mind', 'changed_mind', 'found_cheaper_elsewhere', 'wrong_address', 'ordered_by_mistake'])[1 + FLOOR(f.u_reason * 5)::INT]
            WHEN f.cancel_kind = 'seller' THEN 'out_of_stock' WHEN f.cancel_kind = 'not_shipped' THEN 'not_shipped'
            WHEN f.is_lost THEN 'parcel_lost' WHEN f.failed_raw IS NOT NULL THEN 'delivery_failed' ELSE 'returned' END AS cancel_reason,
       CASE WHEN x.cancelled_at IS NULL THEN NULL WHEN f.never_paid THEN 'system'
            WHEN f.cancel_kind = 'buyer' THEN 'buyer' WHEN f.cancel_kind = 'seller' THEN 'seller' ELSE 'system' END AS cancelled_by,
       x.cancelled_at IS NOT NULL AND f.shipped_raw IS NULL AS cancelled_before_shipping,
       -- Payment arrives when the buyer pays, or when the courier collects the cash.
       CASE WHEN f.is_cod THEN x.delivered_at ELSE x.started_at END AS paid_at,
       x.started_at, CASE WHEN x.started_at IS NOT NULL THEN f.ship_by_raw END AS ship_by_at,
       CASE WHEN x.shipped_at IS NOT NULL THEN GREATEST(f.start_raw + INTERVAL '10 minutes', f.shipped_raw - INTERVAL '1 hour' * (1 + 19 * f.u_label)) END AS label_at,
       x.shipped_at, x.delivered_at, x.completed_at, x.cancelled_at,
       COALESCE(x.shipped_at > f.ship_by_raw, FALSE) AS shipped_late,
       f.transit_days, f.is_lost, f.failed_raw IS NOT NULL AS is_refused, f.first_attempt_fails,
       f.attempt1_raw, f.attempt2_raw, f.failed_raw, f.returning_raw, f.returned_raw, f.lost_raw,
       f.has_return AND f.ret_requested_raw <= f.seeded_at AS has_return, f.ret_requested_raw, f.ret_answered_raw, f.ret_resolved_raw,
       f.ret_disputed, f.ret_outcome, f.ret_type, f.ret_full, f.u_ret_reason, f.u_reason,
       y.shipping_fee,
       -- What the carrier charges is the same, unless the parcel turns out heavier (one in ten) or lighter. A surcharge
       -- only where the goods are worth several times the delivery, so that no settlement turns negative.
       CASE WHEN x.shipped_at IS NULL THEN NULL
            WHEN seed.h(f.order_id, 11) < 0.10 AND f.items_amount > 8 * y.shipping_fee AND NOT f.has_return THEN seed.round_to(y.shipping_fee::FLOAT8 * (1.1 + 0.4 * seed.h(f.order_id, 12)), f.unit)
            WHEN seed.h(f.order_id, 11) > 0.96 THEN seed.round_to(y.shipping_fee::FLOAT8 * 0.85, f.unit)
            ELSE y.shipping_fee END AS shipping_cost,
       CASE WHEN seed.h(f.order_id, 11) < 0.10 THEN (f.order_weight_grams * (1.15 + 0.5 * seed.h(f.order_id, 12)))::INT
            ELSE (f.order_weight_grams * (0.97 + 0.06 * seed.h(f.order_id, 13)))::INT END AS measured_grams
FROM finished AS f
-- The delivery charge grows with the weight and the service.
CROSS JOIN LATERAL (
  SELECT seed.round_to(f.ship_usd / f.usd_rate * (1 + 0.3 * LEAST(8, FLOOR(f.order_weight_grams / 1000.0)))
           * CASE f.service_level WHEN 'economy' THEN 0.8 WHEN 'express' THEN 1.5 WHEN 'same_day' THEN 2.0 WHEN 'cross_border' THEN 1.2 ELSE 1 END, f.unit) AS shipping_fee
) AS y
CROSS JOIN LATERAL (
  SELECT CASE WHEN f.start_raw <= f.seeded_at THEN f.start_raw END AS started_at,
         CASE WHEN f.shipped_raw <= f.seeded_at THEN f.shipped_raw END AS shipped_at,
         CASE WHEN f.delivered_raw <= f.seeded_at THEN f.delivered_raw END AS delivered_at,
         CASE WHEN f.completed_raw <= f.seeded_at THEN f.completed_raw END AS completed_at,
         CASE WHEN f.cancelled_raw <= f.seeded_at THEN f.cancelled_raw END AS cancelled_at
) AS x;

ANALYZE seed.orders;

-- Parcels are numbered in the order their labels were printed.
CREATE UNLOGGED TABLE seed.shipment_ids AS
SELECT order_id, ROW_NUMBER() OVER (ORDER BY label_at, order_id) AS shipment_id FROM seed.orders WHERE shipped_at IS NOT NULL;

-- ------------------------------------------------------------------ returns
CREATE UNLOGGED TABLE seed.returns AS
SELECT ROW_NUMBER() OVER (ORDER BY o.ret_requested_raw, o.order_id) AS return_id, o.order_id, o.user_id, o.ret_type AS return_type, o.ret_full AS is_full,
       -- A parcel that took long is more often reported as not received.
       CASE WHEN o.ret_type = 'refund_only' AND o.u_ret_reason < 0.30 THEN 'not_received'
            WHEN o.u_ret_reason < 0.22 THEN 'damaged' WHEN o.u_ret_reason < 0.50 THEN 'not_as_described' WHEN o.u_ret_reason < 0.68 THEN 'wrong_item'
            WHEN o.u_ret_reason < 0.80 THEN 'missing_parts' WHEN o.u_ret_reason < 0.86 THEN 'counterfeit' ELSE 'changed_mind' END AS reason,
       CASE WHEN o.ret_resolved_raw <= p.seeded_at THEN o.ret_outcome
            WHEN o.ret_answered_raw > p.seeded_at THEN 'requested'
            WHEN o.ret_disputed THEN 'disputed' ELSE 'accepted' END AS status,
       o.ret_disputed AND o.ret_answered_raw <= p.seeded_at AS is_disputed,
       o.ret_requested_raw AS requested_at,
       CASE WHEN o.ret_resolved_raw <= p.seeded_at THEN o.ret_resolved_raw END AS resolved_at,
       LEAST(p.seeded_at, GREATEST(o.ret_requested_raw, CASE WHEN o.ret_answered_raw <= p.seeded_at THEN o.ret_answered_raw END,
                                   CASE WHEN o.ret_resolved_raw <= p.seeded_at THEN o.ret_resolved_raw END)) AS updated_at
FROM seed.orders AS o CROSS JOIN seed.params AS p
WHERE o.has_return;

-- Which units go back. Everything, when the whole order is returned. Otherwise
-- part of it: the first line of an order with several lines, or all but one
-- unit of a single line.
CREATE UNLOGGED TABLE seed.return_items AS
SELECT ROW_NUMBER() OVER (ORDER BY r.return_id, i.order_item_id) AS return_item_id, r.return_id, r.order_id, i.order_item_id, i.variant_id,
       CASE WHEN r.is_full OR i.order_lines > 1 THEN i.quantity ELSE i.quantity - 1 END AS quantity,
       i.unit_price, i.commission_rate, r.requested_at, r.status, r.return_type, r.resolved_at
FROM seed.returns AS r JOIN seed.items AS i USING (order_id)
WHERE r.is_full OR i.item_no = 1;

ANALYZE seed.shipment_ids, seed.returns, seed.return_items;
