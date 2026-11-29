{{ config(tags=['daily']) }}

-- Each affiliate with a conversion in the last 90 days: what their links sold and earned, ranked within their market.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

recent AS (
    SELECT
        c.affiliate_id,
        COUNT(*) AS conversions,
        COUNT(DISTINCT c.order_id) AS orders,
        SUM(c.line_amount_usd) AS sales_usd,
        SUM(CASE WHEN c.conversion_status IN ('approved', 'paid') THEN c.commission_amount_usd ELSE 0 END) AS commission_usd,
        COUNT_IF(c.conversion_status = 'rejected') AS rejected_conversions
    FROM {{ ref('fct_affiliate_conversions') }} AS c
    INNER JOIN today AS t ON t.market_code = c.market_code
    WHERE c.order_date > DATE_SUB(t.as_of_date, 90)
    GROUP BY c.affiliate_id
)

SELECT
    a.affiliate_id,
    a.user_id,
    a.market_code,
    a.tier,
    a.main_channel,
    a.follower_count,
    a.affiliate_status,
    r.conversions,
    r.orders,
    ROUND(r.sales_usd, 2) AS sales_usd,
    ROUND(r.commission_usd, 2) AS commission_usd,
    ROUND(r.rejected_conversions / NULLIF(r.conversions, 0), 4) AS rejection_rate,
    RANK() OVER (PARTITION BY a.market_code ORDER BY r.sales_usd DESC) AS sales_rank
FROM recent AS r
INNER JOIN {{ ref('dim_affiliates') }} AS a ON a.affiliate_id = r.affiliate_id
ORDER BY a.affiliate_id
