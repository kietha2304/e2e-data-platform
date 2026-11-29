SELECT
    status_change_id,
    product_id,
    from_status,
    to_status,
    reason,
    changed_by,
    changed_at
FROM {{ source('silver_marketplace', 'product_status_history') }}
WHERE NOT _is_deleted
