-- inventory_movements and inventory_levels.
--
-- Stock is taken when an order is placed and given back when the order is
-- cancelled before shipping, when an undelivered parcel is back with the
-- seller, or when returned goods arrive. A shop that uses the platform's
-- fulfilment keeps its stock in one fulfilment centre of its market; other
-- shops hold their own.
--
-- Each variant starts with a first delivery just after it is created. After
-- that the seller restocks in equal lots, each arriving shortly before the
-- sale that would otherwise run the shelf down to its safety level. The ledger
-- therefore never goes below zero, and stock on hand is its sum.
SET work_mem = '128MB';

INSERT INTO inventory_movements (movement_id, variant_id, fulfilment_centre_id, movement_type, quantity, order_item_id, created_at)
WITH first_stock AS (
  SELECT v.variant_id, LEAST(p.seeded_at - INTERVAL '11 minutes', v.created_at + INTERVAL '1 minute' * (1 + 99 * seed.h(v.variant_id, 81))) AS stocked_at,
         5 + FLOOR(145 * POWER(seed.h(v.variant_id, 82), 2))::INT AS quantity,
         -- In one first delivery in thirty, a unit or two arrive broken and are written off at once.
         CASE WHEN seed.h(v.variant_id, 83) < 0.033 THEN 1 + FLOOR(seed.h(v.variant_id, 84) * 2)::INT ELSE 0 END AS broken
  FROM seed.variants AS v CROSS JOIN seed.params AS p
), sold AS (
  SELECT i.order_item_id, i.variant_id, i.ordered_at, i.quantity, f.quantity AS first_quantity, f.stocked_at,
         SUM(i.quantity) OVER (PARTITION BY i.variant_id ORDER BY i.ordered_at, i.order_item_id) AS sold_so_far,
         -- A lot is about a third of the year's sales of the variant.
         GREATEST(5, CEIL(SUM(i.quantity) OVER (PARTITION BY i.variant_id) * 0.3))::INT AS lot
  FROM seed.items AS i JOIN first_stock AS f USING (variant_id)
), needed AS (
  SELECT s.*, CEIL(GREATEST(0, s.sold_so_far - s.first_quantity + CEIL(s.lot * 0.2))::NUMERIC / s.lot)::INT AS lots_so_far FROM sold AS s
), restocks AS (
  SELECT n.variant_id, n.lot, n.ordered_at, n.stocked_at, n.order_item_id,
         n.lots_so_far - COALESCE(LAG(n.lots_so_far) OVER (PARTITION BY n.variant_id ORDER BY n.ordered_at, n.order_item_id), 0) AS new_lots
  FROM needed AS n
)
SELECT ROW_NUMBER() OVER (ORDER BY m.created_at, m.variant_id, m.movement_type), m.variant_id, s.fulfilment_centre_id, m.movement_type, m.quantity, m.order_item_id, m.created_at
FROM (
  SELECT variant_id, 'restock' AS movement_type, quantity + broken AS quantity, NULL::BIGINT AS order_item_id, stocked_at AS created_at FROM first_stock
  UNION ALL
  SELECT variant_id, 'adjustment', -broken, NULL, stocked_at + INTERVAL '10 minutes' FROM first_stock WHERE broken > 0
  UNION ALL
  SELECT variant_id, 'restock', new_lots * lot, NULL, GREATEST(stocked_at + INTERVAL '1 minute', ordered_at - INTERVAL '1 hour' * (2 + 70 * seed.h(order_item_id, 85)))
  FROM restocks WHERE new_lots > 0
  UNION ALL
  SELECT variant_id, 'sale', -quantity, order_item_id, ordered_at FROM seed.items
  UNION ALL
  SELECT i.variant_id, 'cancellation', i.quantity, i.order_item_id, CASE WHEN o.cancelled_before_shipping THEN o.cancelled_at ELSE o.returned_raw END
  FROM seed.items AS i JOIN seed.orders AS o USING (order_id) CROSS JOIN seed.params AS p
  WHERE o.cancelled_before_shipping OR (o.is_refused AND o.returned_raw <= p.seeded_at)
  UNION ALL
  SELECT variant_id, 'return', quantity, order_item_id, resolved_at FROM seed.return_items WHERE status = 'refunded' AND return_type = 'return_and_refund'
) AS m
JOIN seed.variants AS v USING (variant_id)
JOIN seed.shops AS s ON s.shop_id = v.shop_id;

-- The level at which the seller centre warns: about three weeks of sales.
INSERT INTO inventory_levels (inventory_level_id, variant_id, fulfilment_centre_id, quantity_on_hand, reorder_point, updated_at)
SELECT v.variant_id, v.variant_id, s.fulfilment_centre_id, m.on_hand, GREATEST(2, CEIL(m.sold * 0.06))::INT, m.last_at
FROM seed.variants AS v
JOIN seed.shops AS s USING (shop_id)
JOIN (SELECT variant_id, SUM(quantity)::INT AS on_hand, -COALESCE(SUM(quantity) FILTER (WHERE movement_type = 'sale'), 0) AS sold, MAX(created_at) AS last_at
      FROM inventory_movements GROUP BY variant_id) AS m USING (variant_id)
ORDER BY v.variant_id;
