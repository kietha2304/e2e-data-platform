WITH products AS (
    SELECT
        shop_id,
        COUNT(*) AS products,
        COUNT_IF(product_status = 'active') AS active_products
    FROM {{ ref('stg_marketplace__products') }}
    GROUP BY shop_id
),

staff AS (
    SELECT shop_id, COUNT_IF(is_active) AS staff_count
    FROM {{ ref('stg_marketplace__shop_staff') }}
    GROUP BY shop_id
)

SELECT
    s.shop_id,
    s.owner_user_id,
    s.market_code,
    m.currency_code,
    s.shop_name,
    s.shop_type,
    s.shop_status,
    s.is_cross_border,
    s.ships_from_country,
    s.fulfilment_type,
    s.in_free_shipping_programme,
    s.in_cashback_programme,
    s.rating_average,
    s.rating_count,
    s.follower_count,
    s.wallet_balance,
    s.ad_credit_balance,
    COALESCE(p.products, 0) AS products,
    COALESCE(p.active_products, 0) AS active_products,
    COALESCE(t.staff_count, 0) AS staff_count,
    s.joined_at,
    CAST(FROM_UTC_TIMESTAMP(s.joined_at, m.timezone) AS DATE) AS joined_date,
    CAST(DATE_TRUNC('month', FROM_UTC_TIMESTAMP(s.joined_at, m.timezone)) AS DATE) AS joined_month
FROM {{ ref('stg_marketplace__shops') }} AS s
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
LEFT JOIN products AS p ON p.shop_id = s.shop_id
LEFT JOIN staff AS t ON t.shop_id = s.shop_id
ORDER BY s.shop_id
