SELECT
    fulfilment_centre_id,
    market_code,
    code,
    name,
    city,
    is_active
FROM {{ source('silver_marketplace', 'fulfilment_centres') }}
WHERE NOT _is_deleted
