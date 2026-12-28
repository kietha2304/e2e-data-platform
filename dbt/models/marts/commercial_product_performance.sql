{{ config(tags=['daily']) }}

-- Each product with activity in the last 90 days: what it sold, who looked, its
-- rating and returns, and its rank in its top-level category and market.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

activity AS (
    SELECT
        d.product_id,
        SUM(CASE WHEN d.activity_date > DATE_SUB(t.as_of_date, 30) THEN d.orders ELSE 0 END) AS orders_30d,
        SUM(CASE WHEN d.activity_date > DATE_SUB(t.as_of_date, 30) THEN d.units_sold ELSE 0 END) AS units_sold_30d,
        SUM(CASE WHEN d.activity_date > DATE_SUB(t.as_of_date, 30) THEN d.sales_amount_usd ELSE 0 END) AS sales_usd_30d,
        SUM(CASE WHEN d.activity_date > DATE_SUB(t.as_of_date, 30) THEN d.page_views ELSE 0 END) AS page_views_30d,
        SUM(CASE WHEN d.activity_date > DATE_SUB(t.as_of_date, 30) THEN d.unique_visitors ELSE 0 END) AS visitors_30d,
        SUM(d.units_sold) AS units_sold_90d,
        SUM(d.sales_amount_usd) AS sales_usd_90d
    FROM {{ ref('fct_product_daily') }} AS d
    INNER JOIN today AS t ON t.market_code = d.market_code
    WHERE d.activity_date > DATE_SUB(t.as_of_date, 90)
    GROUP BY d.product_id
),

returned AS (
    SELECT i.product_id, SUM(i.returned_quantity) AS returned_units, SUM(i.quantity) AS units
    FROM {{ ref('fct_order_items') }} AS i
    INNER JOIN today AS t ON t.market_code = i.market_code
    WHERE i.is_confirmed AND NOT i.is_cancelled AND i.order_date > DATE_SUB(t.as_of_date, 90)
    GROUP BY i.product_id
),

ratings AS (
    SELECT product_id, COUNT(*) AS rating_count, AVG(rating) AS rating_average
    FROM {{ ref('fct_product_reviews') }}
    WHERE is_published
    GROUP BY product_id
)

SELECT
    p.product_id,
    p.shop_id,
    p.market_code,
    p.product_title,
    p.level1_category_id,
    p.level1_category_name,
    p.product_status,
    a.orders_30d,
    a.units_sold_30d,
    ROUND(a.sales_usd_30d, 2) AS sales_usd_30d,
    a.page_views_30d,
    a.visitors_30d,
    ROUND(a.orders_30d / NULLIF(a.visitors_30d, 0), 4) AS conversion_rate_30d,
    a.units_sold_90d,
    ROUND(a.sales_usd_90d, 2) AS sales_usd_90d,
    ROUND(r.returned_units / NULLIF(r.units, 0), 4) AS return_rate_90d,
    COALESCE(g.rating_count, 0) AS rating_count,
    ROUND(g.rating_average, 2) AS rating_average,
    RANK() OVER (PARTITION BY p.market_code, p.level1_category_id ORDER BY a.sales_usd_30d DESC) AS sales_rank_in_category
FROM activity AS a
INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = a.product_id
LEFT JOIN returned AS r ON r.product_id = a.product_id
LEFT JOIN ratings AS g ON g.product_id = a.product_id
ORDER BY p.product_id
