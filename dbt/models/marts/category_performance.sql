WITH sales AS (
    SELECT
        p.category_id,
        COUNT(DISTINCT i.order_id) AS orders,
        SUM(i.quantity) AS units_sold,
        SUM(i.net_amount) AS net_revenue,
        SUM(i.cost_amount) AS cost_of_goods,
        SUM(i.margin_amount) AS gross_margin,
        SUM(i.returned_quantity) AS returned_units
    FROM {{ ref('fct_order_items') }} AS i
    INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = i.product_id
    WHERE i.is_completed
    GROUP BY p.category_id
),

ratings AS (
    SELECT
        p.category_id,
        COUNT(*) AS review_count,
        ROUND(AVG(r.rating), 2) AS average_rating
    FROM {{ ref('fct_product_reviews') }} AS r
    INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = r.product_id
    WHERE r.is_published
    GROUP BY p.category_id
),

catalogue AS (
    SELECT category_id, COUNT(*) AS products, COUNT_IF(is_active) AS active_products
    FROM {{ ref('dim_products') }}
    GROUP BY category_id
)

SELECT
    c.category_id,
    c.category_name,
    c.department_name,
    COALESCE(k.products, 0) AS products,
    COALESCE(k.active_products, 0) AS active_products,
    COALESCE(s.orders, 0) AS orders,
    COALESCE(s.units_sold, 0) AS units_sold,
    COALESCE(s.net_revenue, 0) AS net_revenue,
    COALESCE(s.cost_of_goods, 0) AS cost_of_goods,
    COALESCE(s.gross_margin, 0) AS gross_margin,
    ROUND(s.gross_margin / NULLIF(s.net_revenue, 0), 4) AS gross_margin_rate,
    COALESCE(s.returned_units, 0) AS returned_units,
    ROUND(s.returned_units / NULLIF(s.units_sold, 0), 4) AS return_rate,
    COALESCE(r.review_count, 0) AS review_count,
    r.average_rating
FROM {{ ref('dim_categories') }} AS c
LEFT JOIN catalogue AS k ON k.category_id = c.category_id
LEFT JOIN sales AS s ON s.category_id = c.category_id
LEFT JOIN ratings AS r ON r.category_id = c.category_id
