{{ config(partition_by=['months(follow_date)']) }}

-- One row per user following a shop, now or in the past.
SELECT
    f.follow_id,
    f.user_id,
    f.shop_id,
    s.market_code,
    f.is_active,
    CAST(FROM_UTC_TIMESTAMP(f.created_at, m.timezone) AS DATE) AS follow_date,
    f.created_at AS followed_at,
    f.updated_at
FROM {{ ref('stg_marketplace__shop_follows') }} AS f
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = f.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(f.created_at, m.timezone) AS DATE)) AS DATE), s.market_code, f.shop_id, CAST(FROM_UTC_TIMESTAMP(f.created_at, m.timezone) AS DATE)
