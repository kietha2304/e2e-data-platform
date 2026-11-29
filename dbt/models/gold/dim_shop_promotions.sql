-- One row per promotion a seller runs in their own shop.
WITH items AS (
    SELECT shop_promotion_id, COUNT(*) AS variants
    FROM {{ ref('stg_marketplace__shop_promotion_items') }}
    GROUP BY shop_promotion_id
)

SELECT
    p.shop_promotion_id,
    p.shop_id,
    s.market_code,
    p.name AS promotion_name,
    p.promotion_type,
    p.promotion_status,
    p.starts_at,
    p.ends_at,
    CAST(FROM_UTC_TIMESTAMP(p.starts_at, m.timezone) AS DATE) AS start_date,
    CAST(FROM_UTC_TIMESTAMP(p.ends_at, m.timezone) AS DATE) AS end_date,
    ROUND((UNIX_TIMESTAMP(p.ends_at) - UNIX_TIMESTAMP(p.starts_at)) / 86400, 1) AS duration_days,
    COALESCE(i.variants, 0) AS variants
FROM {{ ref('stg_marketplace__shop_promotions') }} AS p
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = p.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
LEFT JOIN items AS i ON i.shop_promotion_id = p.shop_promotion_id
ORDER BY p.shop_id, p.shop_promotion_id
