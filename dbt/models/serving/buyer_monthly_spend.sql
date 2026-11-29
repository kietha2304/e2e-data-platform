-- What a buyer spent and saved per month.
SELECT
    user_id,
    CAST(DATE_TRUNC('month', order_date) AS DATE) AS order_month,
    CAST(COUNT(*) AS INT) AS orders,
    CAST(SUM(total_amount) AS DECIMAL(16, 2)) AS spent,
    CAST(SUM(shop_voucher_amount + platform_voucher_amount + coins_redeemed_amount + shipping_discount_amount) AS DECIMAL(16, 2)) AS saved
FROM {{ ref('fct_orders') }}
WHERE is_confirmed AND NOT is_cancelled
GROUP BY user_id, CAST(DATE_TRUNC('month', order_date) AS DATE)
ORDER BY user_id, order_month
