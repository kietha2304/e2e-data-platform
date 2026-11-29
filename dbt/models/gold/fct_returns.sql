-- One row per return or refund request.
WITH items AS (
    SELECT return_id, COUNT(*) AS lines, SUM(quantity) AS units
    FROM {{ ref('stg_marketplace__return_items') }}
    GROUP BY return_id
)

SELECT
    r.return_id,
    r.order_id,
    r.user_id,
    o.shop_id,
    o.market_code,
    o.currency_code,
    r.return_type,
    r.reason AS return_reason,
    r.return_status,
    r.is_disputed,
    r.return_status = 'refunded' AS is_refunded,
    COALESCE(i.lines, 0) AS lines,
    COALESCE(i.units, 0) AS units,
    r.refund_amount,
    ROUND(r.refund_amount * o.usd_rate, 2) AS refund_amount_usd,
    CAST(FROM_UTC_TIMESTAMP(r.requested_at, m.timezone) AS DATE) AS request_date,
    r.requested_at,
    r.resolved_at,
    ROUND((UNIX_TIMESTAMP(r.resolved_at) - UNIX_TIMESTAMP(r.requested_at)) / 3600, 1) AS hours_to_resolve
FROM {{ ref('stg_marketplace__returns') }} AS r
INNER JOIN {{ ref('fct_orders') }} AS o ON o.order_id = r.order_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = o.market_code
LEFT JOIN items AS i ON i.return_id = r.return_id
ORDER BY o.market_code, o.shop_id, r.requested_at
