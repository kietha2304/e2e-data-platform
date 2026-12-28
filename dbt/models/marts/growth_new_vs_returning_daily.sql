-- Sales from first-time and from returning buyers, per market and day.
SELECT
    o.market_code,
    o.order_date,
    COUNT(DISTINCT CASE WHEN b.first_order_date = o.order_date THEN o.user_id END) AS new_buyers,
    COUNT(DISTINCT CASE WHEN b.first_order_date < o.order_date THEN o.user_id END) AS returning_buyers,
    COUNT_IF(b.first_order_date = o.order_date) AS new_buyer_orders,
    COUNT_IF(b.first_order_date < o.order_date) AS returning_buyer_orders,
    ROUND(SUM(CASE WHEN b.first_order_date = o.order_date THEN o.items_amount_usd ELSE 0 END), 2) AS new_buyer_gmv_usd,
    ROUND(SUM(CASE WHEN b.first_order_date < o.order_date THEN o.items_amount_usd ELSE 0 END), 2) AS returning_buyer_gmv_usd,
    ROUND(SUM(CASE WHEN b.first_order_date < o.order_date THEN o.items_amount_usd ELSE 0 END) / NULLIF(SUM(o.items_amount_usd), 0), 4) AS returning_share_of_gmv
FROM {{ ref('fct_orders') }} AS o
INNER JOIN {{ ref('dim_buyers') }} AS b ON b.user_id = o.user_id
WHERE o.is_confirmed AND NOT o.is_cancelled
GROUP BY o.market_code, o.order_date
ORDER BY o.market_code, o.order_date
