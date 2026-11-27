SELECT
    review_id,
    product_id,
    customer_id,
    order_item_id,
    rating,
    review_status,
    review_status = 'published' AS is_published,
    reviewed_at,
    CAST(reviewed_at AS DATE) AS review_date
FROM {{ ref('stg_shop__product_reviews') }}
