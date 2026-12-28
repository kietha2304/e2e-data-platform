-- Every buyer scored on how recently, how often and how much they buy, within their market.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

buyers AS (
    SELECT
        o.user_id,
        o.market_code,
        DATEDIFF(t.as_of_date, MAX(o.order_date)) AS recency_days,
        COUNT(*) AS frequency,
        SUM(o.items_amount_usd) AS monetary_usd,
        COUNT_IF(o.is_cod) / COUNT(*) AS cod_share
    FROM {{ ref('fct_orders') }} AS o
    INNER JOIN today AS t ON t.market_code = o.market_code
    WHERE o.is_confirmed AND NOT o.is_cancelled
    GROUP BY o.user_id, o.market_code, t.as_of_date
),

scored AS (
    SELECT
        *,
        NTILE(5) OVER (PARTITION BY market_code ORDER BY recency_days DESC) AS recency_score,
        NTILE(5) OVER (PARTITION BY market_code ORDER BY frequency) AS frequency_score,
        NTILE(5) OVER (PARTITION BY market_code ORDER BY monetary_usd) AS monetary_score
    FROM buyers
)

SELECT
    user_id,
    market_code,
    recency_days,
    frequency,
    ROUND(monetary_usd, 2) AS monetary_usd,
    ROUND(cod_share, 4) AS cod_share,
    recency_score,
    frequency_score,
    monetary_score,
    CASE
        WHEN recency_score >= 4 AND frequency_score >= 4 AND monetary_score >= 4 THEN 'champions'
        WHEN recency_score >= 3 AND frequency_score >= 4 THEN 'loyal'
        WHEN recency_score >= 4 AND frequency_score <= 2 THEN 'new'
        WHEN recency_score <= 2 AND frequency_score >= 4 THEN 'at_risk'
        WHEN recency_score <= 2 AND frequency_score <= 2 THEN 'lapsed'
        ELSE 'regular'
    END AS segment
FROM scored
ORDER BY market_code, user_id
