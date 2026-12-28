{{ config(tags=['daily']) }}

-- Sales per market, category and month.
SELECT
    i.market_code,
    CAST(DATE_TRUNC('month', i.order_date) AS DATE) AS month_start,
    c.level1_category_name,
    c.level2_category_name,
    COUNT(DISTINCT i.order_id) AS orders,
    COUNT(DISTINCT i.shop_id) AS selling_shops,
    COUNT(DISTINCT i.product_id) AS products_sold,
    SUM(i.quantity) AS units_sold,
    ROUND(SUM(i.line_amount_usd), 2) AS gmv_usd,
    ROUND(SUM(i.returned_quantity) / NULLIF(SUM(i.quantity), 0), 4) AS return_rate,
    ROUND(SUM(CASE WHEN i.is_ad_attributed THEN i.line_amount_usd ELSE 0 END) / NULLIF(SUM(i.line_amount_usd), 0), 4) AS ad_attributed_share
FROM {{ ref('fct_order_items') }} AS i
INNER JOIN {{ ref('dim_categories') }} AS c ON c.category_id = i.category_id
WHERE i.is_confirmed AND NOT i.is_cancelled
GROUP BY i.market_code, CAST(DATE_TRUNC('month', i.order_date) AS DATE), c.level1_category_name, c.level2_category_name
ORDER BY 1, 2, 3, 4
