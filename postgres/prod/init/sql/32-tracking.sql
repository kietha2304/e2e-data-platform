-- Sorting five million scans by time is this session's main work.
SET work_mem = '128MB';

-- shipment_tracking_events: the scans of every parcel. The shipments table
-- itself is loaded by 43-shipments.sql, from the same working table.

-- The moments of each parcel's journey, planned in 20-lifecycle.sql, with the
-- scans in between. A step that falls after "now" is left empty: it has not
-- happened yet. Most local parcels are scanned only at pickup and on the
-- courier's round; one in twenty is also scanned at a sorting hub or two; a
-- cross-border parcel is scanned at the hub where it enters the country.
CREATE UNLOGGED TABLE seed.parcels AS
SELECT s.shipment_id, o.order_id, o.market_code, o.logistics_channel_id, o.is_cod, o.fulfilment_centre_id, o.shop_city, o.label_at, o.shipped_at, x.hubs,
       seed.city_of(o.shipping_address_id, m.cities) AS buyer_city,
       CASE WHEN x.hubs >= 1 THEN t.hub1_at END AS hub1_at,
       CASE WHEN x.hubs >= 2 THEN t.hub2_at END AS hub2_at,
       CASE WHEN x.hubs >= 2 THEN t.hub3_at END AS hub3_at,
       t.out1_at,
       CASE WHEN o.first_attempt_fails AND o.attempt1_raw <= p.seeded_at THEN o.attempt1_raw END AS failed1_at,
       CASE WHEN o.attempt2_raw - INTERVAL '1 hour' * (1 + 3 * x.u) <= p.seeded_at THEN o.attempt2_raw - INTERVAL '1 hour' * (1 + 3 * x.u) END AS out2_at,
       CASE WHEN o.is_refused AND o.attempt2_raw <= p.seeded_at THEN o.attempt2_raw END AS failed2_at,
       o.delivered_at,
       CASE WHEN o.is_refused AND o.returning_raw <= p.seeded_at THEN o.returning_raw END AS returning_at,
       CASE WHEN o.is_refused AND o.returned_raw <= p.seeded_at THEN o.returned_raw END AS returned_at,
       CASE WHEN o.lost_raw <= p.seeded_at THEN o.lost_raw END AS lost_at
FROM seed.orders AS o
JOIN seed.shipment_ids AS s USING (order_id)
JOIN seed.markets AS m USING (market_code)
CROSS JOIN seed.params AS p
CROSS JOIN LATERAL (
  SELECT seed.h(o.order_id, 71) AS u,
         CASE WHEN o.is_cross_border THEN 1 WHEN o.service_level = 'same_day' OR seed.h(o.order_id, 72) < 0.95 THEN 0 WHEN seed.h(o.order_id, 72) < 0.99 THEN 1 ELSE 2 END AS hubs,
         -- The time on the road until the courier loads the parcel for delivery.
         (COALESCE(o.attempt1_raw - o.shipped_at, INTERVAL '1 hour' * 24 * o.transit_days)) * (0.80 + 0.12 * seed.h(o.order_id, 73)) AS road
) AS x
CROSS JOIN LATERAL (
  SELECT CASE WHEN o.shipped_at + x.road * (CASE WHEN x.hubs = 1 THEN 0.5 ELSE 0.15 END) <= p.seeded_at THEN o.shipped_at + x.road * (CASE WHEN x.hubs = 1 THEN 0.5 ELSE 0.15 END) END AS hub1_at,
         CASE WHEN o.shipped_at + x.road * 0.45 <= p.seeded_at THEN o.shipped_at + x.road * 0.45 END AS hub2_at,
         CASE WHEN o.shipped_at + x.road * 0.85 <= p.seeded_at THEN o.shipped_at + x.road * 0.85 END AS hub3_at,
         CASE WHEN NOT o.is_lost AND o.shipped_at + x.road <= p.seeded_at THEN o.shipped_at + x.road END AS out1_at
) AS t;
ANALYZE seed.parcels;

INSERT INTO shipment_tracking_events (tracking_event_id, shipment_id, event_code, location_city, event_at)
SELECT ROW_NUMBER() OVER (ORDER BY e.event_at, c.shipment_id, e.step), c.shipment_id, e.event_code, e.location_city, e.event_at
FROM seed.parcels AS c
LEFT JOIN seed.fcs AS fc USING (fulfilment_centre_id)
CROSS JOIN LATERAL (VALUES (1, 'label_created', COALESCE(fc.city, c.shop_city), c.label_at),
                           (2, 'picked_up', COALESCE(fc.city, c.shop_city), c.shipped_at),
                           (3, 'arrived_at_hub', CASE WHEN c.hubs = 1 THEN c.buyer_city ELSE COALESCE(fc.city, c.shop_city) END, c.hub1_at),
                           (4, 'departed_hub', COALESCE(fc.city, c.shop_city), c.hub2_at),
                           (5, 'arrived_at_hub', c.buyer_city, c.hub3_at),
                           (6, 'out_for_delivery', c.buyer_city, c.out1_at),
                           (7, 'delivery_attempt_failed', c.buyer_city, c.failed1_at),
                           (8, 'out_for_delivery', c.buyer_city, c.out2_at),
                           (9, 'delivery_attempt_failed', c.buyer_city, c.failed2_at),
                           (10, 'delivered', c.buyer_city, c.delivered_at),
                           (11, 'returning_to_sender', c.buyer_city, c.returning_at),
                           (12, 'returned_to_sender', COALESCE(fc.city, c.shop_city), c.returned_at),
                           (13, 'lost', NULL, c.lost_at)) AS e(step, event_code, location_city, event_at)
WHERE e.event_at IS NOT NULL;
