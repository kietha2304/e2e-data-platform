WITH orders AS (
    SELECT
        customer_id,
        COUNT(*) AS lifetime_orders,
        COUNT_IF(is_completed) AS completed_orders,
        SUM(CASE WHEN is_completed THEN net_revenue ELSE 0 END) AS lifetime_revenue,
        MIN(order_date) AS first_order_date,
        MAX(order_date) AS last_order_date
    FROM {{ ref('fct_orders') }}
    GROUP BY customer_id
),

returns AS (
    SELECT customer_id, COUNT(DISTINCT return_id) AS returns
    FROM {{ ref('fct_returns') }}
    GROUP BY customer_id
),

tickets AS (
    SELECT customer_id, COUNT(*) AS support_tickets
    FROM {{ ref('fct_support_tickets') }}
    GROUP BY customer_id
),

-- The category the customer has spent most on.
favourites AS (
    SELECT customer_id, MAX_BY(category_name, spent) AS favourite_category
    FROM (
        SELECT i.customer_id, p.category_name, SUM(i.net_amount) AS spent
        FROM {{ ref('fct_order_items') }} AS i
        INNER JOIN {{ ref('dim_products') }} AS p ON p.product_id = i.product_id
        WHERE i.is_completed
        GROUP BY i.customer_id, p.category_name
    ) AS by_category
    GROUP BY customer_id
)

SELECT
    c.customer_id,
    c.full_name,
    c.email,
    c.segment,
    c.country_name,
    c.region,
    c.signup_channel,
    c.customer_since,
    COALESCE(o.lifetime_orders, 0) AS lifetime_orders,
    COALESCE(o.completed_orders, 0) AS completed_orders,
    COALESCE(o.lifetime_revenue, 0) AS lifetime_revenue,
    ROUND(o.lifetime_revenue / NULLIF(o.completed_orders, 0), 2) AS average_order_value,
    o.first_order_date,
    o.last_order_date,
    DATEDIFF(CURRENT_DATE(), o.last_order_date) AS days_since_last_order,
    COALESCE(r.returns, 0) AS returns,
    COALESCE(t.support_tickets, 0) AS support_tickets,
    f.favourite_category,
    CASE
        WHEN o.customer_id IS NULL THEN 'never ordered'
        WHEN DATEDIFF(CURRENT_DATE(), o.last_order_date) > 90 THEN 'lapsed'
        WHEN o.completed_orders >= 6 THEN 'loyal'
        WHEN o.completed_orders >= 2 THEN 'repeat'
        ELSE 'new'
    END AS lifecycle_stage
FROM {{ ref('dim_customers') }} AS c
LEFT JOIN orders AS o ON o.customer_id = c.customer_id
LEFT JOIN returns AS r ON r.customer_id = c.customer_id
LEFT JOIN tickets AS t ON t.customer_id = c.customer_id
LEFT JOIN favourites AS f ON f.customer_id = c.customer_id
