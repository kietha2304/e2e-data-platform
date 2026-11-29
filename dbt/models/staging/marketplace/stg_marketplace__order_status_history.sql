SELECT
    status_change_id,
    order_id,
    from_status,
    to_status,
    changed_at
FROM {{ source('silver_marketplace', 'order_status_history') }}
WHERE NOT _is_deleted
