WITH returned AS (
    SELECT
        p.category_id,
        r.return_reason,
        COUNT(DISTINCT r.return_id) AS returns,
        SUM(r.quantity) AS returned_units,
        SUM(r.returned_amount) AS returned_amount
    FROM {{ ref('fct_returns') }} AS r
    INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = r.product_id
    WHERE r.return_status <> 'rejected'
    GROUP BY p.category_id, r.return_reason
),

sold AS (
    SELECT p.category_id, SUM(i.quantity) AS units_sold
    FROM {{ ref('fct_order_items') }} AS i
    INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = i.product_id
    WHERE i.is_completed
    GROUP BY p.category_id
)

SELECT
    CONCAT_WS('|', r.category_id, r.return_reason) AS returns_key,
    r.category_id,
    c.category_name,
    c.department_name,
    r.return_reason,
    r.returns,
    r.returned_units,
    r.returned_amount,
    s.units_sold,
    -- Units returned for this reason as a share of all units the category sold.
    ROUND(r.returned_units / NULLIF(s.units_sold, 0), 4) AS return_rate
FROM returned AS r
INNER JOIN {{ ref('dim_categories') }} AS c ON c.category_id = r.category_id
LEFT JOIN sold AS s ON s.category_id = r.category_id
