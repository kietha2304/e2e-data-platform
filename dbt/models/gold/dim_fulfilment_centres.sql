SELECT
    fulfilment_centre_id,
    market_code,
    code AS fulfilment_centre_code,
    name AS fulfilment_centre_name,
    city,
    is_active
FROM {{ ref('stg_marketplace__fulfilment_centres') }}
ORDER BY market_code, fulfilment_centre_id
