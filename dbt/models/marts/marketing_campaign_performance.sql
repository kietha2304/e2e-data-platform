-- What each platform campaign sold: the lines bought at campaign prices, and
-- everything ordered in the market while it ran.
WITH campaign_lines AS (
    SELECT
        campaign_id,
        COUNT(DISTINCT order_id) AS campaign_orders,
        COUNT(DISTINCT user_id) AS campaign_buyers,
        COUNT(DISTINCT shop_id) AS campaign_shops,
        SUM(quantity) AS campaign_units,
        SUM(line_amount_usd) AS campaign_gmv_usd,
        SUM(seller_discount_amount * usd_rate) AS seller_discount_usd
    FROM {{ ref('fct_order_items') }}
    WHERE campaign_id IS NOT NULL AND is_confirmed AND NOT is_cancelled
    GROUP BY campaign_id
),

market_days AS (
    SELECT
        c.campaign_id,
        COUNT(*) AS market_orders,
        SUM(o.items_amount_usd) AS market_gmv_usd
    FROM {{ ref('dim_platform_campaigns') }} AS c
    INNER JOIN {{ ref('fct_orders') }} AS o
        ON o.market_code = c.market_code AND o.ordered_at >= c.starts_at AND o.ordered_at < c.ends_at
    WHERE o.is_confirmed AND NOT o.is_cancelled
    GROUP BY c.campaign_id
)

SELECT
    c.campaign_id,
    c.market_code,
    c.campaign_name,
    c.campaign_type,
    c.start_date,
    c.end_date,
    c.enrolled_shops,
    c.enrolled_variants,
    COALESCE(l.campaign_orders, 0) AS campaign_orders,
    COALESCE(l.campaign_buyers, 0) AS campaign_buyers,
    COALESCE(l.campaign_shops, 0) AS campaign_shops,
    COALESCE(l.campaign_units, 0) AS campaign_units,
    ROUND(COALESCE(l.campaign_gmv_usd, 0), 2) AS campaign_gmv_usd,
    ROUND(COALESCE(l.seller_discount_usd, 0), 2) AS seller_discount_usd,
    COALESCE(d.market_orders, 0) AS market_orders,
    ROUND(COALESCE(d.market_gmv_usd, 0), 2) AS market_gmv_usd
FROM {{ ref('dim_platform_campaigns') }} AS c
LEFT JOIN campaign_lines AS l ON l.campaign_id = c.campaign_id
LEFT JOIN market_days AS d ON d.campaign_id = c.campaign_id
ORDER BY c.market_code, c.start_date, c.campaign_id
