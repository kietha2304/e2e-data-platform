WITH parcels AS (
    SELECT
        carrier_id,
        COUNT(*) AS shipments,
        COUNT_IF(is_delivered) AS delivered,
        COUNT_IF(shipment_status = 'lost') AS lost,
        ROUND(AVG(days_in_transit), 2) AS average_days_in_transit,
        ROUND(COUNT_IF(is_on_time) / NULLIF(COUNT_IF(is_delivered), 0), 4) AS on_time_delivery_rate,
        SUM(shipping_cost) AS shipping_cost
    FROM {{ ref('fct_shipments') }}
    GROUP BY carrier_id
)

SELECT
    c.carrier_id,
    c.carrier_name,
    c.service_level,
    c.promised_delivery_days,
    COALESCE(p.shipments, 0) AS shipments,
    COALESCE(p.delivered, 0) AS delivered,
    COALESCE(p.lost, 0) AS lost,
    p.average_days_in_transit,
    p.on_time_delivery_rate,
    COALESCE(p.shipping_cost, 0) AS shipping_cost,
    ROUND(p.shipping_cost / NULLIF(p.shipments, 0), 2) AS cost_per_shipment
FROM {{ ref('dim_carriers') }} AS c
LEFT JOIN parcels AS p ON p.carrier_id = c.carrier_id
