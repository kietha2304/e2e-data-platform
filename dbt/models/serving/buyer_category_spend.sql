-- What a buyer spent per top-level category.
WITH level1 AS (
    SELECT DISTINCT level1_category_id, level1_category_name FROM {{ ref('dim_categories') }}
)

SELECT
    i.user_id,
    c.level1_category_name AS category_name,
    CAST(COUNT(DISTINCT i.order_id) AS INT) AS orders,
    CAST(SUM(i.quantity) AS INT) AS units,
    CAST(SUM(i.line_amount) AS DECIMAL(16, 2)) AS spent
FROM {{ ref('fct_order_items') }} AS i
INNER JOIN level1 AS c ON c.level1_category_id = i.level1_category_id
WHERE i.is_confirmed AND NOT i.is_cancelled
GROUP BY i.user_id, c.level1_category_name
ORDER BY i.user_id, category_name
