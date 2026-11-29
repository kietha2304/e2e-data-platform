-- The ledger of shops' prepaid advertising credit.
SELECT
    t.ad_credit_transaction_id,
    t.shop_id,
    s.market_code,
    m.currency_code,
    t.transaction_type,
    t.amount,
    ROUND(t.amount * x.usd_rate, 2) AS amount_usd,
    CAST(FROM_UTC_TIMESTAMP(t.created_at, m.timezone) AS DATE) AS transaction_date,
    t.created_at AS transacted_at
FROM {{ ref('stg_marketplace__ad_credit_transactions') }} AS t
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = t.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
LEFT JOIN {{ ref('dim_exchange_rates') }} AS x
    ON x.currency_code = m.currency_code
    AND x.date_day = CAST(FROM_UTC_TIMESTAMP(t.created_at, m.timezone) AS DATE)
ORDER BY s.market_code, t.shop_id, t.created_at
