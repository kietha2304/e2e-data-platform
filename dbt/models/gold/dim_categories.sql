-- One row per level 3 category, the level products are listed in, with the
-- two levels above it.
SELECT
    c3.category_id,
    c3.name AS category_name,
    c2.category_id AS level2_category_id,
    c2.name AS level2_category_name,
    c1.category_id AS level1_category_id,
    c1.name AS level1_category_name,
    c3.is_active
FROM {{ ref('stg_marketplace__categories') }} AS c3
INNER JOIN {{ ref('stg_marketplace__categories') }} AS c2 ON c2.category_id = c3.parent_category_id
INNER JOIN {{ ref('stg_marketplace__categories') }} AS c1 ON c1.category_id = c2.parent_category_id
WHERE c3.level = 3
ORDER BY c1.category_id, c2.category_id, c3.category_id
