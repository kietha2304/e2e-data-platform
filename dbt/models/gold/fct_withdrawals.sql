-- One row per transfer from a seller's wallet to their bank.
SELECT
    w.withdrawal_id,
    w.shop_id,
    s.market_code,
    m.currency_code,
    w.amount,
    w.bank_name,
    w.withdrawal_status,
    CAST(FROM_UTC_TIMESTAMP(w.requested_at, m.timezone) AS DATE) AS request_date,
    w.requested_at,
    w.completed_at,
    ROUND((UNIX_TIMESTAMP(w.completed_at) - UNIX_TIMESTAMP(w.requested_at)) / 3600, 1) AS hours_to_complete
FROM {{ ref('stg_marketplace__shop_withdrawals') }} AS w
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = w.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
ORDER BY s.market_code, w.shop_id, w.requested_at
