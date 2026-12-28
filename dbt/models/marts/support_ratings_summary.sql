{{ config(tags=['daily']) }}

-- Product ratings per market, top-level category and month.
SELECT
    r.market_code,
    CAST(DATE_TRUNC('month', r.review_date) AS DATE) AS month_start,
    p.level1_category_name,
    COUNT(*) AS reviews,
    ROUND(AVG(r.rating), 2) AS average_rating,
    ROUND(COUNT_IF(r.rating <= 2) / COUNT(*), 4) AS low_rating_share,
    ROUND(COUNT_IF(r.has_media) / COUNT(*), 4) AS with_media_share,
    ROUND(COUNT_IF(r.has_seller_reply) / COUNT(*), 4) AS seller_reply_rate
FROM {{ ref('fct_product_reviews') }} AS r
LEFT JOIN {{ ref('dim_products') }} AS p ON p.product_id = r.product_id
WHERE r.is_published
GROUP BY r.market_code, CAST(DATE_TRUNC('month', r.review_date) AS DATE), p.level1_category_name
ORDER BY 1, 2, 3
