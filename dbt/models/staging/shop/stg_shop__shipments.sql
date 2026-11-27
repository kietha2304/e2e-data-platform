SELECT
    shipment_id,
    order_id,
    warehouse_id,
    carrier_id,
    tracking_number,
    status AS shipment_status,
    shipping_cost,
    created_at AS requested_at,
    shipped_at,
    promised_delivery_date,
    delivered_at
FROM {{ source('silver_shop', 'shipments') }}
WHERE NOT _is_deleted
