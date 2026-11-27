-- The categories products are listed in, each with its department.
SELECT
    c.category_id,
    c.category_name,
    d.category_id AS department_id,
    d.category_name AS department_name,
    c.is_active
FROM {{ ref('stg_shop__categories') }} AS c
INNER JOIN {{ ref('stg_shop__categories') }} AS d
    ON d.category_id = c.parent_category_id
