-- One row per penalty given to a shop.
SELECT
    p.penalty_id,
    p.shop_id,
    s.market_code,
    p.violation_type,
    p.points,
    p.order_id,
    p.product_id,
    p.quarter,
    CAST(FROM_UTC_TIMESTAMP(p.issued_at, m.timezone) AS DATE) AS issue_date,
    p.issued_at
FROM {{ ref('stg_marketplace__shop_penalty_points') }} AS p
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = p.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
ORDER BY s.market_code, p.shop_id, p.issued_at
