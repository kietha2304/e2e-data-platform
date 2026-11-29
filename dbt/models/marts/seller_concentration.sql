-- How concentrated sales are: shops ranked by their sales of the last 90 days
-- and cut into hundredths, per market. The top hundredth usually holds a large share.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

shop_sales AS (
    SELECT o.market_code, o.shop_id, SUM(o.items_amount_usd) AS gmv_usd
    FROM {{ ref('fct_orders') }} AS o
    INNER JOIN today AS t ON t.market_code = o.market_code
    WHERE o.is_confirmed AND NOT o.is_cancelled AND o.order_date > DATE_SUB(t.as_of_date, 90)
    GROUP BY o.market_code, o.shop_id
),

ranked AS (
    SELECT
        market_code,
        shop_id,
        gmv_usd,
        NTILE(100) OVER (PARTITION BY market_code ORDER BY gmv_usd DESC) AS percentile
    FROM shop_sales
)

SELECT
    market_code,
    percentile,
    COUNT(*) AS shops,
    ROUND(SUM(gmv_usd), 2) AS gmv_usd,
    ROUND(SUM(gmv_usd) / SUM(SUM(gmv_usd)) OVER (PARTITION BY market_code), 4) AS share_of_gmv,
    ROUND(SUM(SUM(gmv_usd)) OVER (PARTITION BY market_code ORDER BY percentile) / SUM(SUM(gmv_usd)) OVER (PARTITION BY market_code), 4) AS cumulative_share_of_gmv
FROM ranked
GROUP BY market_code, percentile
ORDER BY market_code, percentile
