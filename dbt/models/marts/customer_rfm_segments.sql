-- Recency, frequency and monetary value of every customer who has bought,
-- each scored from 1 (worst fifth) to 5 (best fifth).
WITH buyers AS (
    SELECT
        customer_id,
        DATEDIFF(CURRENT_DATE(), MAX(order_date)) AS recency_days,
        COUNT(*) AS frequency,
        SUM(net_revenue) AS monetary
    FROM {{ ref('fct_orders') }}
    WHERE is_completed
    GROUP BY customer_id
),

scored AS (
    SELECT
        *,
        NTILE(5) OVER (ORDER BY recency_days DESC) AS recency_score,
        NTILE(5) OVER (ORDER BY frequency) AS frequency_score,
        NTILE(5) OVER (ORDER BY monetary) AS monetary_score
    FROM buyers
)

SELECT
    customer_id,
    recency_days,
    frequency,
    monetary,
    recency_score,
    frequency_score,
    monetary_score,
    CASE
        WHEN recency_score >= 4 AND frequency_score >= 4 THEN 'champions'
        WHEN recency_score >= 3 AND frequency_score >= 3 THEN 'loyal'
        WHEN recency_score >= 4 THEN 'new or promising'
        WHEN recency_score <= 2 AND frequency_score >= 3 THEN 'at risk'
        WHEN recency_score <= 2 AND frequency_score <= 2 THEN 'hibernating'
        ELSE 'needs attention'
    END AS rfm_segment
FROM scored
