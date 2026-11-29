{{ config(tags=['daily']) }}

-- Sign-ups per market, day, platform and source, and how many of them went on to buy.
SELECT
    u.market_code,
    u.member_since AS signup_date,
    u.signup_platform,
    u.signup_source,
    COUNT(*) AS sign_ups,
    COUNT_IF(DATEDIFF(b.first_order_date, u.member_since) <= 7) AS ordered_within_7d,
    COUNT_IF(DATEDIFF(b.first_order_date, u.member_since) <= 30) AS ordered_within_30d,
    COUNT(b.user_id) AS ordered_ever,
    ROUND(COUNT_IF(DATEDIFF(b.first_order_date, u.member_since) <= 7) / NULLIF(COUNT(*), 0), 4) AS conversion_rate_7d,
    ROUND(COUNT_IF(DATEDIFF(b.first_order_date, u.member_since) <= 30) / NULLIF(COUNT(*), 0), 4) AS conversion_rate_30d
FROM {{ ref('dim_users') }} AS u
LEFT JOIN {{ ref('dim_buyers') }} AS b ON b.user_id = u.user_id
GROUP BY u.market_code, u.member_since, u.signup_platform, u.signup_source
ORDER BY u.market_code, signup_date, u.signup_platform, u.signup_source
