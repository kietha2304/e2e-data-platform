SELECT
    purchase_order_id,
    supplier_id,
    warehouse_id,
    status AS purchase_order_status,
    ordered_at,
    expected_at,
    received_at
FROM {{ source('silver_shop', 'purchase_orders') }}
WHERE NOT _is_deleted
