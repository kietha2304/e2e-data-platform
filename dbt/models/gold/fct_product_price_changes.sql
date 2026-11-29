-- One row per change of a variant's selling price.
SELECT
    h.price_change_id,
    h.variant_id,
    v.product_id,
    v.shop_id,
    s.market_code,
    m.currency_code,
    h.reason AS change_reason,
    h.old_price,
    h.new_price,
    h.new_price - h.old_price AS price_change,
    ROUND((h.new_price - h.old_price) / NULLIF(h.old_price, 0) * 100, 2) AS price_change_percent,
    CASE
        WHEN h.old_price IS NULL THEN 'initial'
        WHEN h.new_price > h.old_price THEN 'increase'
        WHEN h.new_price < h.old_price THEN 'decrease'
        ELSE 'unchanged'
    END AS direction,
    CAST(FROM_UTC_TIMESTAMP(h.changed_at, m.timezone) AS DATE) AS change_date,
    h.changed_at
FROM {{ ref('stg_marketplace__product_price_history') }} AS h
INNER JOIN {{ ref('dim_variants') }} AS v ON v.variant_id = h.variant_id
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = v.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
ORDER BY s.market_code, v.shop_id, h.variant_id, h.changed_at
