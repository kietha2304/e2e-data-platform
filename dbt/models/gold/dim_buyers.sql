-- One row per user who has bought: what describes them as a buyer. A purchase
-- is a confirmed order that is not cancelled.
WITH orders AS (
    SELECT
        user_id,
        MAX(market_code) AS market_code,
        MAX(currency_code) AS currency_code,
        MIN(order_date) AS first_order_date,
        MAX(order_date) AS last_order_date,
        COUNT(*) AS orders,
        COUNT(DISTINCT shop_id) AS shops_bought_from,
        SUM(total_quantity) AS units,
        SUM(total_amount) AS lifetime_spend,
        SUM(total_amount_usd) AS lifetime_spend_usd,
        SUM(items_amount_usd) AS lifetime_gmv_usd,
        COUNT_IF(is_cod) AS cod_orders
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed AND NOT is_cancelled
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
    o.first_order_date,
    CAST(DATE_TRUNC('month', o.first_order_date) AS DATE) AS first_order_month,
    o.last_order_date,
    o.orders,
    o.orders > 1 AS is_repeat_buyer,
    o.shops_bought_from,
    o.units,
    o.lifetime_spend,
    ROUND(o.lifetime_spend_usd, 2) AS lifetime_spend_usd,
    ROUND(o.lifetime_gmv_usd, 2) AS lifetime_gmv_usd,
    ROUND(o.cod_orders / NULLIF(o.orders, 0), 4) AS cod_share,
    f.level1_category_id AS favourite_level1_category_id,
    c.level1_category_name AS favourite_category
FROM orders AS o
LEFT JOIN favourites AS f ON f.user_id = o.user_id
LEFT JOIN level1 AS c ON c.level1_category_id = f.level1_category_id
ORDER BY o.user_id
