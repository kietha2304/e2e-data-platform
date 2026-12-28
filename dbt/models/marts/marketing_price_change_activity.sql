{{ config(tags=['daily']) }}

-- Price rises and cuts per market, month and reason, and how large they were. First prices are left out.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', change_date) AS DATE) AS month_start,
    change_reason,
    COUNT_IF(direction = 'increase') AS price_rises,
    COUNT_IF(direction = 'decrease') AS price_cuts,
    ROUND(AVG(CASE WHEN direction = 'increase' THEN price_change_percent END), 2) AS average_rise_percent,
    ROUND(AVG(CASE WHEN direction = 'decrease' THEN -price_change_percent END), 2) AS average_cut_percent,
    COUNT(DISTINCT variant_id) AS variants_changed,
    COUNT(DISTINCT shop_id) AS shops
FROM {{ ref('fct_product_price_changes') }}
WHERE direction IN ('increase', 'decrease')
GROUP BY market_code, CAST(DATE_TRUNC('month', change_date) AS DATE), change_reason
ORDER BY market_code, month_start, change_reason
