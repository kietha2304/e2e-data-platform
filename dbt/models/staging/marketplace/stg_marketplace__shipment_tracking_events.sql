SELECT
    tracking_event_id,
    shipment_id,
    event_code,
    location_city,
    event_at
FROM {{ source('silver_marketplace', 'shipment_tracking_events') }}
WHERE NOT _is_deleted
