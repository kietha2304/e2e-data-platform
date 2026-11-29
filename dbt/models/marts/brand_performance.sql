{{ config(tags=['daily']) }}

-- What each brand sold per market and month. Unbranded goods are left out.
SELECT
    i.market_code,
    CAST(DATE_TRUNC('month', i.order_date) AS DATE) AS month_start,
    p.brand_id,
    p.brand_name,
    p.is_authorised_brand,
    COUNT(DISTINCT i.order_id) AS orders,
    COUNT(DISTINCT i.shop_id) AS selling_shops,
    COUNT(DISTINCT i.product_id) AS products_sold,
    SUM(i.quantity) AS units_sold,
    ROUND(SUM(i.line_amount_usd), 2) AS gmv_usd
FROM {{ ref('fct_order_items') }} AS i
INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = i.product_id
WHERE i.is_confirmed AND NOT i.is_cancelled AND p.brand_id IS NOT NULL
GROUP BY i.market_code, CAST(DATE_TRUNC('month', i.order_date) AS DATE), p.brand_id, p.brand_name, p.is_authorised_brand
ORDER BY i.market_code, month_start, p.brand_id
