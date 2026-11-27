WITH reviews AS (
    SELECT
        product_id,
        COUNT(*) AS review_count,
        ROUND(AVG(rating), 2) AS average_rating,
        ROUND(COUNT_IF(rating = 5) / COUNT(*), 4) AS five_star_share,
        ROUND(COUNT_IF(rating <= 2) / COUNT(*), 4) AS low_rating_share,
        MAX(reviewed_at) AS last_reviewed_at
    FROM {{ ref('fct_product_reviews') }}
    WHERE is_published
    GROUP BY product_id
)

SELECT
    p.product_id,
    p.sku,
    p.product_name,
    p.category_name,
    p.brand_name,
    r.review_count,
    r.average_rating,
    r.five_star_share,
    r.low_rating_share,
    r.last_reviewed_at
FROM reviews AS r
INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = r.product_id
