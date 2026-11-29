SELECT
    shipment_id,
    order_id,
    logistics_channel_id,
    tracking_number,
    status AS shipment_status,
    handover_method,
    fulfilment_centre_id,
    weight_grams,
    shipping_cost,
    cod_amount,
    delivery_attempts,
    created_at,
    picked_up_at,
    delivered_at,
    updated_at
FROM {{ source('silver_marketplace', 'shipments') }}
WHERE NOT _is_deleted
