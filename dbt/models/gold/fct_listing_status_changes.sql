-- Every change of a product listing's status: review, delisting and bans.
SELECT
    h.status_change_id,
    h.product_id,
    p.shop_id,
    p.market_code,
    p.level1_category_id,
    h.from_status,
    h.to_status,
    h.reason,
    h.changed_by,
    CAST(FROM_UTC_TIMESTAMP(h.changed_at, m.timezone) AS DATE) AS change_date,
    h.changed_at
FROM {{ ref('stg_marketplace__product_status_history') }} AS h
INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = h.product_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = p.market_code
ORDER BY p.market_code, p.shop_id, h.changed_at
