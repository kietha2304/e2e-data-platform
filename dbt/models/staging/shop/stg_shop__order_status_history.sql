SELECT
    status_change_id,
    order_id,
    status AS order_status,
    changed_at
FROM {{ source('silver_shop', 'order_status_history') }}
WHERE NOT _is_deleted
