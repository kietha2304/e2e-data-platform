WITH stock AS (
    SELECT
        product_id,
        SUM(quantity_on_hand) AS stock_on_hand,
        SUM(quantity_reserved) AS stock_reserved,
        SUM(stock_value) AS stock_value,
        COUNT_IF(is_out_of_stock) AS warehouses_out_of_stock
    FROM {{ ref('fct_inventory_levels') }}
    GROUP BY product_id
),

recent_sales AS (
    SELECT product_id, SUM(quantity_out) AS units_sold_30d
    FROM {{ ref('fct_inventory_movements') }}
    WHERE movement_type = 'sale' AND movement_date >= DATE_SUB(CURRENT_DATE(), 30)
    GROUP BY product_id
),

on_order AS (
    SELECT product_id, SUM(quantity_ordered) AS units_on_order
    FROM {{ ref('fct_purchase_order_items') }}
    WHERE purchase_order_status = 'sent'
    GROUP BY product_id
)

SELECT
    p.product_id,
    p.sku,
    p.product_name,
    p.category_name,
    p.supplier_name,
    p.is_active,
    COALESCE(s.stock_on_hand, 0) AS stock_on_hand,
    COALESCE(s.stock_reserved, 0) AS stock_reserved,
    COALESCE(s.stock_value, 0) AS stock_value,
    COALESCE(s.warehouses_out_of_stock, 0) AS warehouses_out_of_stock,
    COALESCE(r.units_sold_30d, 0) AS units_sold_30d,
    COALESCE(o.units_on_order, 0) AS units_on_order,
    -- How long the stock lasts at the rate of the last 30 days.
    ROUND(s.stock_on_hand / NULLIF(r.units_sold_30d / 30, 0), 1) AS days_of_cover,
    CASE
        WHEN COALESCE(s.stock_on_hand, 0) = 0 THEN 'out of stock'
        WHEN COALESCE(r.units_sold_30d, 0) = 0 THEN 'no recent sales'
        WHEN s.stock_on_hand / (r.units_sold_30d / 30) < 7 THEN 'critical'
        WHEN s.stock_on_hand / (r.units_sold_30d / 30) < 21 THEN 'low'
        WHEN s.stock_on_hand / (r.units_sold_30d / 30) > 90 THEN 'overstocked'
        ELSE 'healthy'
    END AS stock_status
FROM {{ ref('dim_products') }} AS p
LEFT JOIN stock AS s ON s.product_id = p.product_id
LEFT JOIN recent_sales AS r ON r.product_id = p.product_id
LEFT JOIN on_order AS o ON o.product_id = p.product_id
