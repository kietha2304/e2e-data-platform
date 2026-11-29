WITH default_addresses AS (
    SELECT user_id, MAX_BY(city, is_default) AS city
    FROM {{ ref('stg_marketplace__user_addresses') }}
    GROUP BY user_id
)

SELECT
    u.user_id,
    u.market_code,
    m.currency_code,
    u.username,
    u.email,
    u.full_name,
    u.phone,
    a.city,
    u.signup_platform,
    u.signup_source,
    u.user_status,
    u.is_seller,
    u.coin_balance,
    u.created_at AS signed_up_at,
    CAST(FROM_UTC_TIMESTAMP(u.created_at, m.timezone) AS DATE) AS member_since,
    CAST(DATE_TRUNC('month', FROM_UTC_TIMESTAMP(u.created_at, m.timezone)) AS DATE) AS signup_month
FROM {{ ref('stg_marketplace__users') }} AS u
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = u.market_code
LEFT JOIN default_addresses AS a ON a.user_id = u.user_id
ORDER BY u.user_id
