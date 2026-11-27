-- shipments: one parcel per paid order, and a second one for some.

INSERT INTO shipments (shipment_id, order_id, warehouse_id, carrier_id, tracking_number, status, shipping_cost,
                       shipped_at, promised_delivery_date, delivered_at, created_at, updated_at)
SELECT ROW_NUMBER() OVER (ORDER BY s.created_at, s.order_id, s.parcel),
       s.order_id, s.warehouse_id, s.carrier_id,
       'TRK' || s.carrier_id || LPAD(s.order_id::TEXT, 9, '0') || s.parcel,
       CASE WHEN s.delivered_at IS NOT NULL THEN 'delivered'
            WHEN s.is_lost AND s.shipped_at < p.seeded_at - INTERVAL '15 days' THEN 'lost'
            WHEN s.shipped_at IS NOT NULL THEN 'in_transit'
            ELSE 'preparing' END,
       -- What the carrier charges: its base rate, more for a heavier parcel.
       ROUND(((ARRAY[4.2, 3.9, 4.5, 3.6, 5.1, 4.4, 9.8, 2.9])[s.carrier_id] * (0.8 + 0.6 * s.u_cost) + 0.35 * s.n_items)::NUMERIC, 2),
       s.shipped_at, s.promised_date, s.delivered_at, s.created_at,
       GREATEST(s.created_at, s.shipped_at, s.delivered_at)
FROM (
  SELECT o.order_id, 1 AS parcel, o.warehouse_id, o.carrier_id, o.n_items, o.is_lost, o.u_method AS u_cost,
         o.paid_at AS created_at, o.shipped_at, o.promised_date, o.delivered_at
  FROM seed.orders AS o
  WHERE o.paid_at IS NOT NULL AND o.status <> 'cancelled'
  UNION ALL
  -- 8% of orders with several lines ship in two parcels; the second follows a day or two later.
  SELECT o.order_id, 2, o.warehouse_id, o.carrier_id, 1, FALSE, o.u_fail,
         o.paid_at,
         CASE WHEN o.shipped_at + INTERVAL '1 day' * (0.3 + 1.7 * o.u_fail) <= p.seeded_at
              THEN o.shipped_at + INTERVAL '1 day' * (0.3 + 1.7 * o.u_fail) END,
         o.promised_date,
         CASE WHEN o.delivered_at + INTERVAL '1 day' * (0.3 + 2.2 * o.u_fail) <= p.seeded_at
              THEN o.delivered_at + INTERVAL '1 day' * (0.3 + 2.2 * o.u_fail) END
  FROM seed.orders AS o CROSS JOIN seed.params AS p
  WHERE o.shipped_at IS NOT NULL AND o.n_items >= 2 AND o.u_split < 0.08
) AS s
CROSS JOIN seed.params AS p;
