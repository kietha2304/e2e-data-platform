-- shipments: one parcel per order that was handed to a carrier, from the
-- journeys planned in 32-tracking.sql.

SET work_mem = '128MB';

-- A parcel's status is that of its last scan.
INSERT INTO shipments (shipment_id, order_id, logistics_channel_id, tracking_number, status, handover_method, fulfilment_centre_id, weight_grams, shipping_cost,
                       cod_amount, delivery_attempts, created_at, picked_up_at, delivered_at, updated_at)
SELECT c.shipment_id, c.order_id, c.logistics_channel_id, c.market_code || LPAD(c.logistics_channel_id::TEXT, 2, '0') || LPAD(c.order_id::TEXT, 10, '0'),
       CASE WHEN c.delivered_at IS NOT NULL THEN 'delivered' WHEN c.lost_at IS NOT NULL THEN 'lost'
            WHEN c.returned_at IS NOT NULL THEN 'returned_to_sender' WHEN c.returning_at IS NOT NULL THEN 'returning'
            WHEN c.failed2_at IS NOT NULL THEN 'delivery_failed' WHEN c.out2_at IS NOT NULL THEN 'out_for_delivery'
            WHEN c.failed1_at IS NOT NULL THEN 'delivery_failed' WHEN c.out1_at IS NOT NULL THEN 'out_for_delivery' ELSE 'in_transit' END,
       CASE WHEN c.fulfilment_centre_id IS NOT NULL THEN 'fulfilment_centre' WHEN seed.h(c.order_id, 74) < 0.65 THEN 'pickup' ELSE 'drop_off' END,
       c.fulfilment_centre_id, y.measured_grams, y.shipping_cost, CASE WHEN c.is_cod THEN y.total_amount END,
       (c.out1_at IS NOT NULL)::INT + (c.out2_at IS NOT NULL)::INT,
       c.label_at, c.shipped_at, c.delivered_at,
       GREATEST(c.shipped_at, c.hub1_at, c.hub2_at, c.hub3_at, c.out1_at, c.failed1_at, c.out2_at, c.failed2_at, c.delivered_at, c.returning_at, c.returned_at, c.lost_at)
FROM seed.parcels AS c JOIN seed.order_money AS y USING (order_id)
ORDER BY c.shipment_id;
