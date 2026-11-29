-- One row per live-stream selling session, with what was sold from it.
WITH sales AS (
    SELECT
        live_session_id,
        COUNT(DISTINCT order_id) AS orders,
        SUM(quantity) AS units_sold,
        SUM(line_amount) AS sales_amount,
        SUM(line_amount_usd) AS sales_amount_usd
    FROM {{ ref('fct_order_items') }}
    WHERE live_session_id IS NOT NULL AND is_confirmed AND NOT is_cancelled
    GROUP BY live_session_id
)

SELECT
    l.live_session_id,
    l.shop_id,
    s.market_code,
    l.title,
    CAST(FROM_UTC_TIMESTAMP(l.started_at, m.timezone) AS DATE) AS session_date,
    l.started_at,
    l.ended_at,
    ROUND((UNIX_TIMESTAMP(l.ended_at) - UNIX_TIMESTAMP(l.started_at)) / 60, 0) AS duration_minutes,
    l.peak_viewers,
    l.total_viewers,
    l.likes,
    l.comments,
    COALESCE(x.orders, 0) AS orders,
    COALESCE(x.units_sold, 0) AS units_sold,
    COALESCE(x.sales_amount, 0) AS sales_amount,
    COALESCE(x.sales_amount_usd, 0) AS sales_amount_usd
FROM {{ ref('stg_marketplace__live_sessions') }} AS l
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = l.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
LEFT JOIN sales AS x ON x.live_session_id = l.live_session_id
ORDER BY s.market_code, l.shop_id, l.started_at
