{{ config(tags=['daily']) }}

-- A finance control per market and month of completion: every completed order
-- should have one settlement, each settlement should add up, and what reaches
-- the wallets should equal the settlements.
WITH completed AS (
    SELECT
        o.market_code,
        CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(o.completed_at, m.timezone) AS DATE)) AS DATE) AS month_start,
        o.order_id
    FROM {{ ref('fct_orders') }} AS o
    INNER JOIN {{ ref('dim_markets') }} AS m ON m.market_code = o.market_code
    WHERE o.is_completed
      -- Orders arrive within minutes and settlements with the hourly batch.
      AND o.completed_at <= (SELECT MAX(released_at) FROM {{ ref('fct_settlements') }})
),

settled AS (
    SELECT
        order_id,
        escrow_amount,
        ABS(
            escrow_amount - (
                items_amount - shop_voucher_amount - refund_amount - commission_fee - service_fee - transaction_fee
                + shipping_fee_paid_by_buyer + shipping_rebate_from_platform - actual_shipping_cost
            )
        ) > 0.01 AS does_not_add_up
    FROM {{ ref('fct_settlements') }}
),

income AS (
    SELECT order_id, SUM(amount) AS wallet_income
    FROM {{ ref('fct_wallet_transactions') }}
    WHERE transaction_type = 'order_income'
    GROUP BY order_id
)

SELECT
    c.market_code,
    c.month_start,
    COUNT(*) AS completed_orders,
    COUNT(s.order_id) AS settlements,
    COUNT(*) - COUNT(s.order_id) AS orders_without_settlement,
    COUNT_IF(s.does_not_add_up) AS settlements_that_do_not_add_up,
    COUNT_IF(s.order_id IS NOT NULL AND i.order_id IS NULL) AS settlements_without_wallet_income,
    ROUND(SUM(s.escrow_amount), 2) AS settled_amount,
    ROUND(SUM(i.wallet_income), 2) AS wallet_income_amount,
    ROUND(SUM(COALESCE(s.escrow_amount, 0)) - SUM(COALESCE(i.wallet_income, 0)), 2) AS difference
FROM completed AS c
LEFT JOIN settled AS s ON s.order_id = c.order_id
LEFT JOIN income AS i ON i.order_id = c.order_id
GROUP BY c.market_code, c.month_start
ORDER BY c.market_code, c.month_start
