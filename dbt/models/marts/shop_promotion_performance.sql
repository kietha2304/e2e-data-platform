{{ config(tags=['daily']) }}

-- What sold at sellers' own promotion prices per market and month, and the discount sellers gave for it.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', order_date) AS DATE) AS month_start,
    COUNT_IF(price_source = 'shop_promotion') AS promotion_lines,
    COUNT(DISTINCT CASE WHEN price_source = 'shop_promotion' THEN order_id END) AS promotion_orders,
    COUNT(DISTINCT CASE WHEN price_source = 'shop_promotion' THEN shop_id END) AS promotion_shops,
    SUM(CASE WHEN price_source = 'shop_promotion' THEN quantity ELSE 0 END) AS promotion_units,
    ROUND(SUM(CASE WHEN price_source = 'shop_promotion' THEN line_amount_usd ELSE 0 END), 2) AS promotion_gmv_usd,
    ROUND(SUM(CASE WHEN price_source = 'shop_promotion' THEN seller_discount_amount * usd_rate ELSE 0 END), 2) AS seller_discount_usd,
    ROUND(
        SUM(CASE WHEN price_source = 'shop_promotion' THEN seller_discount_amount * usd_rate ELSE 0 END)
        / NULLIF(SUM(CASE WHEN price_source = 'shop_promotion' THEN (line_amount + seller_discount_amount) * usd_rate ELSE 0 END), 0),
        4
    ) AS discount_rate,
    ROUND(SUM(CASE WHEN price_source = 'shop_promotion' THEN line_amount_usd ELSE 0 END) / NULLIF(SUM(line_amount_usd), 0), 4) AS share_of_gmv
FROM {{ ref('fct_order_items') }}
WHERE is_confirmed AND NOT is_cancelled
GROUP BY market_code, CAST(DATE_TRUNC('month', order_date) AS DATE)
ORDER BY market_code, month_start
