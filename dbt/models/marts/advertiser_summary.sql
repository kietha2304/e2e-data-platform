-- Each advertising shop over the last 90 days: what it spent, what that returned, and how much of its sales came from ads.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

ads AS (
    SELECT
        a.shop_id,
        a.market_code,
        SUM(a.impressions) AS impressions,
        SUM(a.clicks) AS clicks,
        SUM(a.orders) AS ad_orders,
        SUM(a.spend_usd) AS spend_usd,
        SUM(a.sales_amount_usd) AS ad_sales_usd
    FROM {{ ref('fct_ad_daily') }} AS a
    INNER JOIN today AS t ON t.market_code = a.market_code
    WHERE a.stat_date > DATE_SUB(t.as_of_date, 90)
    GROUP BY a.shop_id, a.market_code
),

sales AS (
    SELECT o.shop_id, SUM(o.items_amount_usd) AS gmv_usd
    FROM {{ ref('fct_orders') }} AS o
    INNER JOIN today AS t ON t.market_code = o.market_code
    WHERE o.is_confirmed AND NOT o.is_cancelled AND o.order_date > DATE_SUB(t.as_of_date, 90)
    GROUP BY o.shop_id
)

SELECT
    a.shop_id,
    s.shop_name,
    a.market_code,
    s.shop_type,
    s.ad_credit_balance,
    a.impressions,
    a.clicks,
    a.ad_orders,
    ROUND(a.spend_usd, 2) AS spend_usd,
    ROUND(a.ad_sales_usd, 2) AS ad_sales_usd,
    ROUND(a.ad_sales_usd / NULLIF(a.spend_usd, 0), 2) AS return_on_ad_spend,
    ROUND(COALESCE(x.gmv_usd, 0), 2) AS gmv_usd,
    ROUND(a.ad_sales_usd / NULLIF(x.gmv_usd, 0), 4) AS ad_share_of_sales,
    ROUND(a.spend_usd / NULLIF(x.gmv_usd, 0), 4) AS ad_spend_share_of_sales
FROM ads AS a
INNER JOIN {{ ref('dim_shops') }} AS s ON s.shop_id = a.shop_id
LEFT JOIN sales AS x ON x.shop_id = a.shop_id
ORDER BY a.market_code, a.shop_id
