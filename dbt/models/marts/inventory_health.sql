{{ config(tags=['daily']) }}

-- Stock now per market and top-level category: variants in stock, low and out of stock, and what the stock would sell for.
WITH variants AS (
    SELECT
        l.variant_id,
        p.market_code,
        p.level1_category_id,
        p.level1_category_name,
        SUM(l.quantity_on_hand) AS quantity_on_hand,
        SUM(l.reorder_point) AS reorder_point,
        SUM(l.stock_value_at_price) AS stock_value
    FROM {{ ref('fct_inventory_levels') }} AS l
    INNER JOIN {{ ref('dim_variants') }} AS v ON v.variant_id = l.variant_id
    INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = v.product_id
    WHERE v.is_active AND p.product_status = 'active'
    GROUP BY l.variant_id, p.market_code, p.level1_category_id, p.level1_category_name
)

SELECT
    v.market_code,
    v.level1_category_id,
    v.level1_category_name,
    COUNT(*) AS variants,
    COUNT_IF(v.quantity_on_hand > v.reorder_point) AS in_stock,
    COUNT_IF(v.quantity_on_hand > 0 AND v.quantity_on_hand <= v.reorder_point) AS low_stock,
    COUNT_IF(v.quantity_on_hand = 0) AS out_of_stock,
    ROUND(COUNT_IF(v.quantity_on_hand = 0) / NULLIF(COUNT(*), 0), 4) AS out_of_stock_share,
    SUM(v.quantity_on_hand) AS units_on_hand,
    ROUND(SUM(v.stock_value), 2) AS stock_value,
    ROUND(SUM(v.stock_value) * MAX(m.latest_usd_rate), 2) AS stock_value_usd
FROM variants AS v
LEFT JOIN {{ ref('dim_markets') }} AS m ON m.market_code = v.market_code
GROUP BY v.market_code, v.level1_category_id, v.level1_category_name
ORDER BY v.market_code, v.level1_category_id
