{{ config(tags=['daily']) }}

-- What went into and out of sellers' wallets per market and month, in the market's currency and in US dollars.
SELECT
    w.market_code,
    CAST(DATE_TRUNC('month', w.activity_date) AS DATE) AS month_start,
    w.currency_code,
    COUNT(DISTINCT CASE WHEN w.transaction_type = 'order_income' THEN w.shop_id END) AS shops_paid,
    SUM(CASE WHEN w.transaction_type = 'order_income' THEN w.amount ELSE 0 END) AS order_income,
    SUM(CASE WHEN w.transaction_type = 'withdrawal' THEN -w.amount ELSE 0 END) AS withdrawals,
    SUM(CASE WHEN w.transaction_type = 'ad_top_up' THEN -w.amount ELSE 0 END) AS ad_top_ups,
    SUM(CASE WHEN w.transaction_type = 'penalty' THEN -w.amount ELSE 0 END) AS penalties,
    SUM(CASE WHEN w.transaction_type = 'adjustment' THEN w.amount ELSE 0 END) AS adjustments,
    ROUND(SUM(CASE WHEN w.transaction_type = 'order_income' THEN w.amount * x.usd_rate ELSE 0 END), 2) AS order_income_usd,
    ROUND(SUM(CASE WHEN w.transaction_type = 'withdrawal' THEN -w.amount * x.usd_rate ELSE 0 END), 2) AS withdrawals_usd,
    ROUND(SUM(CASE WHEN w.transaction_type = 'ad_top_up' THEN -w.amount * x.usd_rate ELSE 0 END), 2) AS ad_top_ups_usd,
    ROUND(SUM(CASE WHEN w.transaction_type = 'penalty' THEN -w.amount * x.usd_rate ELSE 0 END), 2) AS penalties_usd,
    ROUND(SUM(CASE WHEN w.transaction_type = 'adjustment' THEN w.amount * x.usd_rate ELSE 0 END), 2) AS adjustments_usd
FROM {{ ref('fct_wallet_transactions') }} AS w
LEFT JOIN {{ ref('dim_exchange_rates') }} AS x ON x.currency_code = w.currency_code AND x.date_day = w.activity_date
GROUP BY w.market_code, CAST(DATE_TRUNC('month', w.activity_date) AS DATE), w.currency_code
ORDER BY w.market_code, month_start
