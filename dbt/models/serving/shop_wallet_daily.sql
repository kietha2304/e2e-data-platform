-- A shop's wallet per day: what came in, what went out, and the balance at the end of the day.
WITH daily AS (
    SELECT
        shop_id,
        activity_date,
        SUM(CASE WHEN transaction_type = 'order_income' THEN amount ELSE 0 END) AS order_income,
        SUM(CASE WHEN transaction_type = 'withdrawal' THEN -amount ELSE 0 END) AS withdrawals,
        SUM(CASE WHEN transaction_type = 'ad_top_up' THEN -amount ELSE 0 END) AS ad_top_ups,
        SUM(CASE WHEN transaction_type = 'penalty' THEN -amount ELSE 0 END) AS penalties,
        SUM(CASE WHEN transaction_type = 'adjustment' THEN amount ELSE 0 END) AS adjustments,
        SUM(amount) AS net_change
    FROM {{ ref('fct_wallet_transactions') }}
    GROUP BY shop_id, activity_date
)

SELECT
    shop_id,
    activity_date,
    CAST(order_income AS DECIMAL(16, 2)) AS order_income,
    CAST(withdrawals AS DECIMAL(16, 2)) AS withdrawals,
    CAST(ad_top_ups AS DECIMAL(16, 2)) AS ad_top_ups,
    CAST(penalties AS DECIMAL(16, 2)) AS penalties,
    CAST(adjustments AS DECIMAL(16, 2)) AS adjustments,
    CAST(net_change AS DECIMAL(16, 2)) AS net_change,
    CAST(SUM(net_change) OVER (PARTITION BY shop_id ORDER BY activity_date) AS DECIMAL(16, 2)) AS closing_balance
FROM daily
ORDER BY shop_id, activity_date
