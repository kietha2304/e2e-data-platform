{{ config(tags=['daily']) }}

-- Shops by the month they opened: how many were verified, listed a product and made a sale, and how long each took.
WITH verified AS (
    SELECT shop_id, MIN(changed_at) AS verified_at
    FROM {{ ref('fct_shop_status_changes') }}
    WHERE from_status = 'pending_review' AND to_status = 'active'
    GROUP BY shop_id
),

listed AS (
    SELECT shop_id, MIN(listed_at) AS first_listed_at
    FROM {{ ref('dim_products') }}
    WHERE listed_at IS NOT NULL
    GROUP BY shop_id
),

sold AS (
    SELECT shop_id, MIN(ordered_at) AS first_sold_at
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed AND NOT is_cancelled
    GROUP BY shop_id
)

SELECT
    s.market_code,
    s.joined_month AS month_start,
    COUNT(*) AS shops_opened,
    COUNT(v.shop_id) AS shops_verified,
    COUNT(l.shop_id) AS shops_with_listing,
    COUNT(o.shop_id) AS shops_with_sale,
    ROUND(COUNT(v.shop_id) / NULLIF(COUNT(*), 0), 4) AS verified_share,
    ROUND(COUNT(l.shop_id) / NULLIF(COUNT(*), 0), 4) AS listing_share,
    ROUND(COUNT(o.shop_id) / NULLIF(COUNT(*), 0), 4) AS sale_share,
    ROUND(AVG((UNIX_TIMESTAMP(v.verified_at) - UNIX_TIMESTAMP(s.joined_at)) / 86400), 1) AS average_days_to_verify,
    ROUND(AVG((UNIX_TIMESTAMP(l.first_listed_at) - UNIX_TIMESTAMP(s.joined_at)) / 86400), 1) AS average_days_to_first_listing,
    ROUND(AVG((UNIX_TIMESTAMP(o.first_sold_at) - UNIX_TIMESTAMP(s.joined_at)) / 86400), 1) AS average_days_to_first_sale
FROM {{ ref('dim_shops') }} AS s
LEFT JOIN verified AS v ON v.shop_id = s.shop_id
LEFT JOIN listed AS l ON l.shop_id = s.shop_id
LEFT JOIN sold AS o ON o.shop_id = s.shop_id
GROUP BY s.market_code, s.joined_month
ORDER BY s.market_code, month_start
