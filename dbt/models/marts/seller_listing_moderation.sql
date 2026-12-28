{{ config(tags=['daily']) }}

-- What the platform's listing review decided per market and month, and the penalties that followed.
WITH listings AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('month', change_date) AS DATE) AS month_start,
        COUNT_IF(from_status = 'pending_review') AS listings_reviewed,
        COUNT_IF(from_status = 'pending_review' AND to_status = 'active') AS listings_approved,
        COUNT_IF(to_status = 'banned') AS listings_banned,
        COUNT_IF(to_status = 'banned' AND reason = 'counterfeit') AS banned_as_counterfeit,
        COUNT_IF(to_status = 'banned' AND reason = 'prohibited_item') AS banned_as_prohibited,
        COUNT_IF(to_status = 'delisted') AS listings_delisted
    FROM {{ ref('fct_listing_status_changes') }}
    GROUP BY market_code, CAST(DATE_TRUNC('month', change_date) AS DATE)
),

shops AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('month', change_date) AS DATE) AS month_start,
        COUNT_IF(from_status = 'pending_review' AND to_status = 'active') AS shops_verified,
        COUNT_IF(to_status = 'suspended') AS shops_suspended,
        COUNT_IF(to_status = 'closed') AS shops_closed
    FROM {{ ref('fct_shop_status_changes') }}
    GROUP BY market_code, CAST(DATE_TRUNC('month', change_date) AS DATE)
),

penalties AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('month', issue_date) AS DATE) AS month_start,
        COUNT(DISTINCT shop_id) AS shops_penalised,
        SUM(points) AS penalty_points
    FROM {{ ref('fct_penalty_points') }}
    GROUP BY market_code, CAST(DATE_TRUNC('month', issue_date) AS DATE)
),

months AS (
    SELECT market_code, month_start FROM listings
    UNION
    SELECT market_code, month_start FROM shops
    UNION
    SELECT market_code, month_start FROM penalties
)

SELECT
    m.market_code,
    m.month_start,
    COALESCE(l.listings_reviewed, 0) AS listings_reviewed,
    COALESCE(l.listings_approved, 0) AS listings_approved,
    COALESCE(l.listings_banned, 0) AS listings_banned,
    COALESCE(l.banned_as_counterfeit, 0) AS banned_as_counterfeit,
    COALESCE(l.banned_as_prohibited, 0) AS banned_as_prohibited,
    COALESCE(l.listings_delisted, 0) AS listings_delisted,
    COALESCE(s.shops_verified, 0) AS shops_verified,
    COALESCE(s.shops_suspended, 0) AS shops_suspended,
    COALESCE(s.shops_closed, 0) AS shops_closed,
    COALESCE(p.shops_penalised, 0) AS shops_penalised,
    COALESCE(p.penalty_points, 0) AS penalty_points
FROM months AS m
LEFT JOIN listings AS l ON l.market_code = m.market_code AND l.month_start = m.month_start
LEFT JOIN shops AS s ON s.market_code = m.market_code AND s.month_start = m.month_start
LEFT JOIN penalties AS p ON p.market_code = m.market_code AND p.month_start = m.month_start
ORDER BY m.market_code, m.month_start
