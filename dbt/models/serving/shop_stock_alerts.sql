-- The variants a shop is out of or running low on, with how fast they sell.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

stock AS (
    SELECT
        l.shop_id,
        l.variant_id,
        l.product_id,
        SUM(l.quantity_on_hand) AS quantity_on_hand,
        SUM(l.reorder_point) AS reorder_point
    FROM {{ ref('fct_inventory_levels') }} AS l
    INNER JOIN {{ ref('dim_variants') }} AS v ON v.variant_id = l.variant_id
    INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = l.product_id
    WHERE v.is_active AND p.product_status = 'active'
    GROUP BY l.shop_id, l.variant_id, l.product_id
    HAVING SUM(l.quantity_on_hand) <= SUM(l.reorder_point)
),

sold AS (
    SELECT i.variant_id, SUM(i.quantity) AS units_sold_30d
    FROM {{ ref('fct_order_items') }} AS i
    INNER JOIN today AS t ON t.market_code = i.market_code
    WHERE i.is_confirmed AND NOT i.is_cancelled AND i.order_date > DATE_SUB(t.as_of_date, 30)
    GROUP BY i.variant_id
)

SELECT
    s.shop_id,
    s.variant_id,
    s.product_id,
    p.product_title,
    v.variant_name,
    v.sku,
    CAST(s.quantity_on_hand AS INT) AS quantity_on_hand,
    CAST(s.reorder_point AS INT) AS reorder_point,
    CAST(COALESCE(d.units_sold_30d, 0) AS INT) AS units_sold_30d,
    CAST(s.quantity_on_hand / NULLIF(d.units_sold_30d / 30.0, 0) AS DECIMAL(8, 1)) AS days_of_cover,
    CASE WHEN s.quantity_on_hand = 0 THEN 'out_of_stock' ELSE 'low_stock' END AS alert_level
FROM stock AS s
INNER JOIN {{ ref('dim_variants') }} AS v ON v.variant_id = s.variant_id
INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = s.product_id
LEFT JOIN sold AS d ON d.variant_id = s.variant_id
ORDER BY s.shop_id, s.variant_id
