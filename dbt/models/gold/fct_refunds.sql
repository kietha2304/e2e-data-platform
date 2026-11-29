-- One row per refund to a buyer.
SELECT
    r.refund_id,
    r.order_id,
    r.payment_id,
    r.return_id,
    o.user_id,
    o.shop_id,
    o.market_code,
    o.currency_code,
    r.reason AS refund_reason,
    r.refund_status,
    r.amount,
    ROUND(r.amount * o.usd_rate, 2) AS amount_usd,
    CAST(FROM_UTC_TIMESTAMP(r.created_at, m.timezone) AS DATE) AS refund_date,
    r.created_at AS refund_started_at
FROM {{ ref('stg_marketplace__refunds') }} AS r
INNER JOIN {{ ref('fct_orders') }} AS o ON o.order_id = r.order_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = o.market_code
ORDER BY o.market_code, o.shop_id, r.created_at
