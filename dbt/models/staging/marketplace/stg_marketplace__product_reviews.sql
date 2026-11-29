SELECT
    review_id,
    order_item_id,
    product_id,
    shop_id,
    user_id,
    rating,
    comment,
    has_media,
    status AS review_status,
    seller_replied_at,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'product_reviews') }}
WHERE NOT _is_deleted
