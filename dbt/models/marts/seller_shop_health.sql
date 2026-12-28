-- Each shop's standing over the last 90 days: sales, service levels against
-- the platform's thresholds, and penalty points this quarter.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

orders AS (
    SELECT
        o.shop_id,
        COUNT(*) AS orders_90d,
        SUM(CASE WHEN NOT o.is_cancelled THEN o.items_amount_usd ELSE 0 END) AS gmv_usd_90d,
        COUNT_IF(o.shipped_at IS NOT NULL) AS shipped_90d,
        COUNT_IF(o.is_late_shipment) AS late_shipments_90d,
        COUNT_IF(o.is_cancelled AND o.cancelled_by = 'seller') AS seller_cancellations_90d,
        COUNT_IF(o.refunded_amount > 0) AS refunded_orders_90d
    FROM {{ ref('fct_orders') }} AS o
    INNER JOIN today AS t ON t.market_code = o.market_code
    WHERE o.is_confirmed AND o.order_date > DATE_SUB(t.as_of_date, 90)
    GROUP BY o.shop_id
),

chats AS (
    SELECT
        c.shop_id,
        COUNT(*) AS chats_90d,
        COUNT_IF(c.is_answered_in_time) AS chats_answered_in_time_90d
    FROM {{ ref('fct_chats') }} AS c
    INNER JOIN today AS t ON t.market_code = c.market_code
    WHERE c.chat_date > DATE_SUB(t.as_of_date, 90)
    GROUP BY c.shop_id
),

penalties AS (
    SELECT p.shop_id, SUM(p.points) AS penalty_points_quarter
    FROM {{ ref('fct_penalty_points') }} AS p
    INNER JOIN today AS t ON t.market_code = p.market_code
    WHERE p.quarter = CONCAT(YEAR(t.as_of_date), '-Q', QUARTER(t.as_of_date))
    GROUP BY p.shop_id
)

SELECT
    s.shop_id,
    s.shop_name,
    s.market_code,
    s.shop_type,
    s.shop_status,
    s.is_cross_border,
    s.joined_date,
    s.rating_average,
    s.rating_count,
    s.active_products,
    COALESCE(o.orders_90d, 0) AS orders_90d,
    ROUND(COALESCE(o.gmv_usd_90d, 0), 2) AS gmv_usd_90d,
    ROUND(o.late_shipments_90d / NULLIF(o.shipped_90d, 0), 4) AS late_shipment_rate,
    ROUND(o.seller_cancellations_90d / NULLIF(o.orders_90d, 0), 4) AS non_fulfilment_rate,
    ROUND(o.refunded_orders_90d / NULLIF(o.orders_90d, 0), 4) AS refund_rate,
    COALESCE(c.chats_90d, 0) AS chats_90d,
    ROUND(c.chats_answered_in_time_90d / NULLIF(c.chats_90d, 0), 4) AS chat_response_rate,
    COALESCE(p.penalty_points_quarter, 0) AS penalty_points_quarter,
    -- The tiers at which the marketplace restricts a shop.
    CASE
        WHEN COALESCE(p.penalty_points_quarter, 0) >= 12 THEN 'restricted'
        WHEN COALESCE(p.penalty_points_quarter, 0) >= 6 THEN 'warned'
        WHEN COALESCE(p.penalty_points_quarter, 0) >= 3 THEN 'watch'
        ELSE 'good'
    END AS standing,
    -- What a shop has to keep to for the preferred badge.
    COALESCE(o.late_shipments_90d / NULLIF(o.shipped_90d, 0) < 0.10, FALSE)
        AND COALESCE(o.seller_cancellations_90d / NULLIF(o.orders_90d, 0) < 0.05, FALSE)
        AND COALESCE(c.chats_answered_in_time_90d / NULLIF(c.chats_90d, 0) >= 0.80, FALSE)
        AND COALESCE(s.rating_average >= 4.5, FALSE) AS meets_preferred_criteria
FROM {{ ref('dim_shops') }} AS s
LEFT JOIN orders AS o ON o.shop_id = s.shop_id
LEFT JOIN chats AS c ON c.shop_id = s.shop_id
LEFT JOIN penalties AS p ON p.shop_id = s.shop_id
ORDER BY s.market_code, s.shop_id
