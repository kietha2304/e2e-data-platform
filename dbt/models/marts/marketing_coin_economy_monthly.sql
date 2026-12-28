{{ config(tags=['daily']) }}

-- Loyalty coins per market and month: earned by reason, spent, expired, and what is left outstanding.
WITH monthly AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('month', transaction_date) AS DATE) AS month_start,
        COUNT(DISTINCT user_id) AS users,
        SUM(CASE WHEN transaction_type = 'earned_order' THEN coins ELSE 0 END) AS earned_on_orders,
        SUM(CASE WHEN transaction_type = 'earned_review' THEN coins ELSE 0 END) AS earned_on_reviews,
        SUM(CASE WHEN transaction_type = 'earned_check_in' THEN coins ELSE 0 END) AS earned_on_check_ins,
        SUM(CASE WHEN transaction_type = 'refunded' THEN coins ELSE 0 END) AS given_back,
        SUM(CASE WHEN transaction_type = 'spent_order' THEN -coins ELSE 0 END) AS spent,
        SUM(CASE WHEN transaction_type = 'expired' THEN -coins ELSE 0 END) AS expired,
        SUM(coins) AS net_change
    FROM {{ ref('fct_coin_transactions') }}
    GROUP BY market_code, CAST(DATE_TRUNC('month', transaction_date) AS DATE)
)

SELECT
    market_code,
    month_start,
    users,
    earned_on_orders,
    earned_on_reviews,
    earned_on_check_ins,
    given_back,
    spent,
    expired,
    net_change,
    SUM(net_change) OVER (PARTITION BY market_code ORDER BY month_start) AS coins_outstanding,
    -- One coin is worth one hundredth of a US dollar.
    ROUND(SUM(net_change) OVER (PARTITION BY market_code ORDER BY month_start) * 0.01, 2) AS outstanding_value_usd
FROM monthly
ORDER BY market_code, month_start
