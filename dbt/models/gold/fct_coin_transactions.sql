{{ config(partition_by=['months(transaction_date)']) }}

-- The ledger of loyalty coins.
SELECT
    c.coin_transaction_id,
    c.user_id,
    u.market_code,
    c.transaction_type,
    c.coins,
    c.order_id,
    CAST(FROM_UTC_TIMESTAMP(c.created_at, m.timezone) AS DATE) AS transaction_date,
    c.created_at AS transacted_at
FROM {{ ref('stg_marketplace__coin_transactions') }} AS c
INNER JOIN {{ ref('stg_marketplace__users') }} AS u ON u.user_id = c.user_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = u.market_code
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(c.created_at, m.timezone) AS DATE)) AS DATE), u.market_code, c.user_id, CAST(FROM_UTC_TIMESTAMP(c.created_at, m.timezone) AS DATE)
