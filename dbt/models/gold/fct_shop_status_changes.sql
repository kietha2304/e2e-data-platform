-- Every change of a shop's status: verification, holidays, suspensions and closures.
SELECT
    h.status_change_id,
    h.shop_id,
    s.market_code,
    s.shop_type,
    h.from_status,
    h.to_status,
    h.reason,
    h.changed_by,
    CAST(FROM_UTC_TIMESTAMP(h.changed_at, m.timezone) AS DATE) AS change_date,
    h.changed_at
FROM {{ ref('stg_marketplace__shop_status_history') }} AS h
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = h.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
ORDER BY s.market_code, h.shop_id, h.changed_at
