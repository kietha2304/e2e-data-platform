-- One row per buyer who has ordered: the summary on their account page.
WITH orders AS (
    SELECT
        user_id,
        MAX(market_code) AS market_code,
        MAX(currency_code) AS currency_code,
        COUNT_IF(NOT is_cancelled) AS orders,
        COUNT_IF(is_completed) AS completed_orders,
        SUM(CASE WHEN NOT is_cancelled THEN total_amount ELSE 0 END) AS total_spent,
        SUM(CASE WHEN NOT is_cancelled THEN shop_voucher_amount + platform_voucher_amount + coins_redeemed_amount + shipping_discount_amount ELSE 0 END) AS total_saved,
        MIN(order_date) AS first_order_date,
        MAX(order_date) AS last_order_date
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed
    GROUP BY user_id
),

favourites AS (
    SELECT user_id, MAX_BY(level1_category_id, spent) AS level1_category_id
    FROM (
        SELECT user_id, level1_category_id, SUM(line_amount) AS spent
        FROM {{ ref('fct_order_items') }}
        WHERE is_confirmed AND NOT is_cancelled AND level1_category_id IS NOT NULL
        GROUP BY user_id, level1_category_id
    )
    GROUP BY user_id
),

level1 AS (
    SELECT DISTINCT level1_category_id, level1_category_name FROM {{ ref('dim_categories') }}
)

SELECT
    o.user_id,
    o.market_code,
    o.currency_code,
    -- Users are loaded hourly and orders within minutes, so a new buyer's account can arrive after their first order.
    COALESCE(u.member_since, o.first_order_date) AS member_since,
    CAST(o.orders AS INT) AS orders,
    CAST(o.completed_orders AS INT) AS completed_orders,
    CAST(o.total_spent AS DECIMAL(16, 2)) AS total_spent,
    CAST(o.total_saved AS DECIMAL(16, 2)) AS total_saved,
    CAST(COALESCE(u.coin_balance, 0) AS INT) AS coin_balance,
    c.level1_category_name AS favourite_category,
    o.last_order_date
FROM orders AS o
LEFT JOIN {{ ref('dim_users') }} AS u ON u.user_id = o.user_id
LEFT JOIN favourites AS f ON f.user_id = o.user_id
LEFT JOIN level1 AS c ON c.level1_category_id = f.level1_category_id
ORDER BY o.user_id
