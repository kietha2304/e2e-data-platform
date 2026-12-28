{{ config(tags=['daily']) }}

-- Delivery per market, carrier, service and month.
SELECT
    market_code,
    CAST(DATE_TRUNC('month', ship_date) AS DATE) AS month_start,
    carrier_name,
    service_level,
    COUNT(*) AS parcels,
    COUNT_IF(is_delivered) AS delivered,
    COUNT_IF(is_delivery_failed) AS failed,
    ROUND(COUNT_IF(is_delivery_failed) / COUNT(*), 4) AS failed_delivery_rate,
    ROUND(COUNT_IF(is_on_time) / NULLIF(COUNT_IF(is_delivered), 0), 4) AS on_time_delivery_rate,
    ROUND(AVG(days_in_transit), 2) AS average_days_in_transit,
    ROUND(COUNT_IF(is_late_shipment) / COUNT(*), 4) AS late_shipment_rate,
    COUNT_IF(is_cod) AS cod_parcels,
    ROUND(COUNT_IF(is_cod AND is_delivery_failed) / NULLIF(COUNT_IF(is_cod), 0), 4) AS cod_refusal_rate,
    ROUND(SUM(shipping_cost_usd), 2) AS shipping_cost_usd,
    ROUND(AVG(scans), 1) AS average_scans
FROM {{ ref('fct_shipments') }}
GROUP BY market_code, CAST(DATE_TRUNC('month', ship_date) AS DATE), carrier_name, service_level
ORDER BY 1, 2, 3, 4
