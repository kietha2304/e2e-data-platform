SELECT
    status_change_id,
    shop_id,
    from_status,
    to_status,
    reason,
    changed_by,
    changed_at
FROM {{ source('silver_marketplace', 'shop_status_history') }}
WHERE NOT _is_deleted
