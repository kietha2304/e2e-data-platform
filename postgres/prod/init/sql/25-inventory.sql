-- purchase_orders, purchase_order_items, inventory_movements and inventory_levels.
--
-- Each supplier restocks every warehouse once every 30 days, on its own day of
-- the cycle, so that on any date some products have just been delivered and
-- others are running low. A delivery arrives a few days before its period
-- starts and brings what the period will sell plus a safety margin, less what
-- is left from before. The stock ledger therefore never goes negative, and
-- stock on hand is exactly the sum of the movements.

-- Units shipped per product, warehouse and restocking period, and the delivery planned for it.
CREATE UNLOGGED TABLE seed.demand AS
WITH per_period AS (
  SELECT i.product_id, o.warehouse_id, pr.supplier_id,
         FLOOR((EXTRACT(EPOCH FROM o.shipped_at) / 86400 - pr.supplier_id % 30) / 30)::INT AS period_no,
         SUM(i.quantity)::INT AS units
  FROM seed.items AS i
  JOIN seed.orders AS o USING (order_id)
  JOIN products AS pr USING (product_id)
  WHERE o.shipped_at IS NOT NULL
  GROUP BY 1, 2, 3, 4
), drawn AS (
  SELECT d.*, p.seeded_at,
         TO_TIMESTAMP((d.period_no * 30 + d.supplier_id % 30) * 86400.0) AS period_start,
         RANDOM() AS u_margin, RANDOM() AS u_forecast, RANDOM() AS u_shrinkage, RANDOM() AS u_short, RANDOM() AS u_fill,
         RANDOM() AS u_found, RANDOM() AS u_arrival,
         LAG(d.units) OVER (PARTITION BY d.product_id, d.warehouse_id ORDER BY d.period_no) AS previous_units
  FROM per_period AS d CROSS JOIN seed.params AS p
), targeted AS (
  SELECT d.*,
         d.period_start + INTERVAL '30 days' > d.seeded_at AS is_current,
         -- One period in 25, a unit is found broken at the stock count and written off.
         CASE WHEN d.u_shrinkage < 0.04 THEN 1 ELSE 0 END AS shrinkage,
         CASE WHEN d.period_start + INTERVAL '30 days' > d.seeded_at
              -- The running period was bought on the last one's sales. Where demand
              -- has since outrun that forecast, the shelf is empty or close to it.
              THEN GREATEST(d.units, CEIL(COALESCE(d.previous_units, d.units * 1.5) * (0.8 + 0.6 * d.u_forecast))::INT)
              -- A past period: what it sold plus a margin of 5% to 40%. One in ten had none.
              ELSE CEIL(d.units * (1 + CASE WHEN d.u_margin < 0.10 THEN 0 ELSE 0.05 + 0.35 * d.u_margin END))::INT
         END + CASE WHEN d.u_shrinkage < 0.04 THEN 1 ELSE 0 END AS stock_wanted
  FROM drawn AS d
)
SELECT t.*,
       GREATEST(0, t.stock_wanted - COALESCE(LAG(t.stock_wanted - t.units - t.shrinkage)
         OVER (PARTITION BY t.product_id, t.warehouse_id ORDER BY t.period_no), 0)) AS quantity_received
FROM targeted AS t;

-- One purchase order per supplier, warehouse and period, numbered in the order
-- they were sent. Suppliers deliver late about one time in six. On top of the
-- received ones, six in ten supplier and warehouse pairs have their next order
-- on its way.
CREATE UNLOGGED TABLE seed.purchase_orders AS
SELECT ROW_NUMBER() OVER (ORDER BY ordered_at, supplier_id, warehouse_id) AS purchase_order_id, *
FROM (
  SELECT g.supplier_id, g.warehouse_id, g.period_no, FALSE AS is_open,
         x.received_at,
         x.received_at - INTERVAL '1 day' * x.actual_lead_days AS ordered_at,
         x.received_at - INTERVAL '1 day' * x.actual_lead_days + INTERVAL '1 day' * s.lead_time_days AS expected_at
  FROM (SELECT DISTINCT supplier_id, warehouse_id, period_no, period_start FROM seed.demand WHERE quantity_received > 0) AS g
  JOIN suppliers AS s USING (supplier_id)
  CROSS JOIN LATERAL (
    SELECT g.period_start - INTERVAL '1 day' * (1 + 4 * RANDOM()) AS received_at,
           s.lead_time_days * (0.72 + 0.3 * RANDOM() + CASE WHEN RANDOM() < 0.12 THEN 0.35 ELSE 0 END) AS actual_lead_days
  ) AS x
  UNION ALL
  SELECT g.supplier_id, g.warehouse_id, g.period_no + 1, TRUE,
         NULL,
         x.ordered_at,
         x.ordered_at + INTERVAL '1 day' * s.lead_time_days
  FROM (SELECT DISTINCT supplier_id, warehouse_id, period_no, seeded_at FROM seed.demand WHERE is_current) AS g
  JOIN suppliers AS s USING (supplier_id)
  CROSS JOIN LATERAL (SELECT g.seeded_at - INTERVAL '1 day' * (0.5 + 9 * RANDOM()) AS ordered_at, RANDOM() AS u_open) AS x
  WHERE x.u_open < 0.6
) AS purchase_orders;

CREATE UNLOGGED TABLE seed.purchase_order_items AS
SELECT ROW_NUMBER() OVER (ORDER BY po.purchase_order_id, d.product_id) AS purchase_order_item_id,
       po.purchase_order_id, po.is_open, d.product_id, d.warehouse_id, po.ordered_at, po.received_at,
       CASE WHEN po.is_open THEN 0 ELSE d.quantity_received END AS quantity_received,
       CASE WHEN po.is_open THEN CEIL(GREATEST(d.units, COALESCE(d.previous_units, 0)) * 1.1)::INT
            -- One line in eight is delivered short: the shop had ordered more than arrived.
            WHEN d.u_short < 0.12 THEN CEIL(d.quantity_received / (0.6 + 0.35 * d.u_fill))::INT
            ELSE d.quantity_received END AS quantity_ordered,
       ROUND((pr.unit_cost * (0.95 + 0.1 * d.u_fill))::NUMERIC, 2) AS unit_cost
FROM seed.demand AS d
JOIN products AS pr USING (product_id)
JOIN seed.purchase_orders AS po
  ON po.supplier_id = d.supplier_id AND po.warehouse_id = d.warehouse_id
 AND po.period_no = d.period_no + CASE WHEN po.is_open THEN 1 ELSE 0 END
WHERE (po.is_open AND d.is_current) OR (NOT po.is_open AND d.quantity_received > 0);

INSERT INTO purchase_orders (purchase_order_id, supplier_id, warehouse_id, status, ordered_at, expected_at, received_at, created_at, updated_at)
SELECT po.purchase_order_id, po.supplier_id, po.warehouse_id,
       CASE WHEN po.is_open THEN 'sent' WHEN i.is_short THEN 'partially_received' ELSE 'received' END,
       po.ordered_at, po.expected_at, po.received_at, po.ordered_at, COALESCE(po.received_at, po.ordered_at)
FROM seed.purchase_orders AS po
JOIN (
  SELECT purchase_order_id, BOOL_OR(quantity_ordered > quantity_received) AS is_short
  FROM seed.purchase_order_items GROUP BY purchase_order_id
) AS i USING (purchase_order_id)
ORDER BY po.purchase_order_id;

INSERT INTO purchase_order_items (purchase_order_item_id, purchase_order_id, product_id, quantity_ordered, quantity_received,
                                  unit_cost, created_at, updated_at)
SELECT purchase_order_item_id, purchase_order_id, product_id, quantity_ordered, quantity_received, unit_cost,
       ordered_at, COALESCE(received_at, ordered_at)
FROM seed.purchase_order_items
ORDER BY purchase_order_item_id;

-- The stock ledger, in the order things happened.
INSERT INTO inventory_movements (movement_id, product_id, warehouse_id, movement_type, quantity,
                                 order_item_id, purchase_order_item_id, created_at)
SELECT ROW_NUMBER() OVER (ORDER BY created_at, product_id, warehouse_id), *
FROM (
  -- Stock leaves with the order's first parcel.
  SELECT i.product_id, o.warehouse_id, 'sale' AS movement_type, -i.quantity AS quantity,
         i.order_item_id, NULL::BIGINT AS purchase_order_item_id, o.shipped_at AS created_at
  FROM seed.items AS i JOIN seed.orders AS o USING (order_id)
  WHERE o.shipped_at IS NOT NULL
  UNION ALL
  SELECT product_id, warehouse_id, 'purchase_receipt', quantity_received, NULL, purchase_order_item_id, received_at
  FROM seed.purchase_order_items
  WHERE NOT is_open
  UNION ALL
  -- Returned goods go back on the shelf unless they arrived damaged.
  SELECT ri.product_id, o.warehouse_id, 'return', ri.quantity, ri.order_item_id, NULL, r.received_at
  FROM seed.return_items AS ri
  JOIN seed.returns AS r USING (return_id)
  JOIN seed.orders AS o ON o.order_id = r.order_id
  WHERE r.received_at IS NOT NULL AND ri.condition <> 'damaged'
  UNION ALL
  -- The unit written off at the stock count. The delivery had allowed for it.
  SELECT product_id, warehouse_id, 'adjustment', -shrinkage, NULL, NULL, period_start - INTERVAL '12 hours'
  FROM seed.demand
  WHERE shrinkage > 0 AND quantity_received > 0
  UNION ALL
  -- A count also turns up a unit or two nobody had on the books.
  SELECT product_id, warehouse_id, 'adjustment', 1 + FLOOR(u_arrival * 3)::INT, NULL, NULL, period_start + INTERVAL '1 day' * (20 * u_arrival)
  FROM seed.demand
  WHERE u_found < 0.02 AND period_start + INTERVAL '1 day' * (20 * u_arrival) <= seeded_at
) AS movements;

-- Every product is stocked in every warehouse; where nothing ever moved the stock is zero.
INSERT INTO inventory_levels (product_id, warehouse_id, quantity_on_hand, quantity_reserved, reorder_point, reorder_quantity, updated_at)
SELECT pr.product_id, w.warehouse_id,
       COALESCE(m.on_hand, 0),
       LEAST(COALESCE(m.on_hand, 0), COALESCE(r.reserved, 0)),
       -- Enough to cover the supplier's lead time at the recent rate of sale, and a third more.
       CEIL(COALESCE(d.units_per_day, 0) * s.lead_time_days * 1.3)::INT,
       GREATEST(1, CEIL(COALESCE(d.units_per_day, 0) * 30))::INT,
       COALESCE(m.last_moved_at, pr.created_at)
FROM products AS pr
CROSS JOIN warehouses AS w
JOIN suppliers AS s USING (supplier_id)
LEFT JOIN (
  SELECT product_id, warehouse_id, SUM(quantity)::INT AS on_hand, MAX(created_at) AS last_moved_at
  FROM inventory_movements GROUP BY 1, 2
) AS m USING (product_id, warehouse_id)
LEFT JOIN (
  -- Promised to orders that are paid and not yet shipped.
  SELECT i.product_id, o.warehouse_id, SUM(i.quantity)::INT AS reserved
  FROM seed.items AS i JOIN seed.orders AS o USING (order_id)
  WHERE o.status = 'paid'
  GROUP BY 1, 2
) AS r USING (product_id, warehouse_id)
LEFT JOIN (
  SELECT product_id, warehouse_id, SUM(units) / 90.0 AS units_per_day
  FROM seed.demand
  WHERE period_start >= seeded_at - INTERVAL '90 days'
  GROUP BY 1, 2
) AS d USING (product_id, warehouse_id)
ORDER BY pr.product_id, w.warehouse_id;
