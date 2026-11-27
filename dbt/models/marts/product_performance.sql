WITH sales AS (
    SELECT
        product_id,
        COUNT(DISTINCT order_id) AS orders,
        SUM(quantity) AS units_sold,
        SUM(net_amount) AS net_revenue,
        SUM(margin_amount) AS gross_margin,
        SUM(returned_quantity) AS returned_units
    FROM {{ ref('fct_order_items') }}
    WHERE is_completed
    GROUP BY product_id
),

ratings AS (
    SELECT product_id, COUNT(*) AS review_count, ROUND(AVG(rating), 2) AS average_rating
    FROM {{ ref('fct_product_reviews') }}
    WHERE is_published
    GROUP BY product_id
),

stock AS (
    SELECT product_id, SUM(quantity_on_hand) AS stock_on_hand
    FROM {{ ref('fct_inventory_levels') }}
    GROUP BY product_id
)

SELECT
    p.product_id,
    p.sku,
    p.product_name,
    p.category_name,
    p.department_name,
    p.brand_name,
    p.list_price,
    p.is_active,
    COALESCE(s.orders, 0) AS orders,
    COALESCE(s.units_sold, 0) AS units_sold,
    COALESCE(s.net_revenue, 0) AS net_revenue,
    COALESCE(s.gross_margin, 0) AS gross_margin,
    ROUND(s.gross_margin / NULLIF(s.net_revenue, 0), 4) AS gross_margin_rate,
    COALESCE(s.returned_units, 0) AS returned_units,
    ROUND(s.returned_units / NULLIF(s.units_sold, 0), 4) AS return_rate,
    COALESCE(r.review_count, 0) AS review_count,
    r.average_rating,
    COALESCE(k.stock_on_hand, 0) AS stock_on_hand,
    RANK() OVER (PARTITION BY p.category_id ORDER BY COALESCE(s.net_revenue, 0) DESC) AS revenue_rank_in_category
FROM {{ ref('dim_products') }} AS p
LEFT JOIN sales AS s ON s.product_id = p.product_id
LEFT JOIN ratings AS r ON r.product_id = p.product_id
LEFT JOIN stock AS k ON k.product_id = p.product_id
