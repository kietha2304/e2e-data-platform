SELECT
    review_id,
    product_id,
    customer_id,
    order_item_id,
    rating,
    title,
    status AS review_status,
    created_at AS reviewed_at
FROM {{ source('silver_shop', 'product_reviews') }}
WHERE NOT _is_deleted
