-- Parcels by the day the warehouse was asked to pack them.
SELECT
    shipment_date,
    COUNT(*) AS shipments,
    COUNT(shipped_at) AS shipped,
    COUNT_IF(is_delivered) AS delivered,
    ROUND(AVG(days_to_ship), 2) AS average_days_to_ship,
    ROUND(AVG(days_in_transit), 2) AS average_days_in_transit,
    COUNT_IF(is_on_time) AS on_time_deliveries,
    COUNT_IF(NOT is_on_time) AS late_deliveries,
    ROUND(COUNT_IF(is_on_time) / NULLIF(COUNT_IF(is_delivered), 0), 4) AS on_time_delivery_rate,
    SUM(shipping_cost) AS shipping_cost
FROM {{ ref('fct_shipments') }}
GROUP BY shipment_date
