-- Who may work in which shop's seller centre, and as what. No personal data: join dim_users for the person.
SELECT
    t.shop_staff_id,
    t.shop_id,
    s.market_code,
    t.user_id,
    t.role,
    t.role = 'owner' AS is_owner,
    t.is_active,
    t.created_at AS granted_at
FROM {{ ref('stg_marketplace__shop_staff') }} AS t
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = t.shop_id
ORDER BY t.shop_id, t.shop_staff_id
