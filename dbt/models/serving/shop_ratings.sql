-- The ratings of each of a shop's products.
SELECT
    r.shop_id,
    r.product_id,
    COALESCE(p.product_title, CONCAT('Product ', CAST(r.product_id AS STRING))) AS product_title,
    CAST(COUNT(*) AS INT) AS rating_count,
    CAST(AVG(r.rating) AS DECIMAL(3, 2)) AS rating_average,
    CAST(COUNT_IF(r.rating = 5) AS INT) AS five_star,
    CAST(COUNT_IF(r.rating = 4) AS INT) AS four_star,
    CAST(COUNT_IF(r.rating = 3) AS INT) AS three_star,
    CAST(COUNT_IF(r.rating = 2) AS INT) AS two_star,
    CAST(COUNT_IF(r.rating = 1) AS INT) AS one_star,
    CAST(COUNT_IF(r.has_seller_reply) AS INT) AS replied_count
FROM {{ ref('fct_product_reviews') }} AS r
LEFT JOIN {{ ref('dim_products') }} AS p ON p.product_id = r.product_id
WHERE r.is_published
GROUP BY r.shop_id, r.product_id, p.product_title
ORDER BY r.shop_id, r.product_id
