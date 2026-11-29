-- One row per product rating.
SELECT
    r.review_id,
    r.order_item_id,
    r.product_id,
    r.shop_id,
    r.user_id,
    s.market_code,
    r.rating,
    r.comment IS NOT NULL AS has_comment,
    r.has_media,
    r.review_status,
    r.review_status = 'published' AS is_published,
    r.seller_replied_at IS NOT NULL AS has_seller_reply,
    ROUND((UNIX_TIMESTAMP(r.seller_replied_at) - UNIX_TIMESTAMP(r.created_at)) / 3600, 1) AS hours_to_reply,
    CAST(FROM_UTC_TIMESTAMP(r.created_at, m.timezone) AS DATE) AS review_date,
    r.created_at AS reviewed_at
FROM {{ ref('stg_marketplace__product_reviews') }} AS r
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = r.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
ORDER BY s.market_code, r.shop_id, r.product_id, r.created_at
