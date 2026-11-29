{{ config(partition_by=['months(scan_date)']) }}

-- One row per scan of a parcel on its way, as the carrier reports it.
SELECT
    e.tracking_event_id,
    e.shipment_id,
    s.order_id,
    s.shop_id,
    s.market_code,
    s.logistics_channel_id,
    s.carrier_name,
    s.service_level,
    e.event_code,
    e.location_city,
    CAST(FROM_UTC_TIMESTAMP(e.event_at, m.timezone) AS DATE) AS scan_date,
    e.event_at AS scanned_at,
    ROUND(
        (UNIX_TIMESTAMP(e.event_at) - UNIX_TIMESTAMP(LAG(e.event_at) OVER (PARTITION BY e.shipment_id ORDER BY e.event_at, e.tracking_event_id))) / 3600,
        1
    ) AS hours_since_previous_scan
FROM {{ ref('stg_marketplace__shipment_tracking_events') }} AS e
INNER JOIN {{ ref('fct_shipments') }} AS s ON s.shipment_id = e.shipment_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(e.event_at, m.timezone) AS DATE)) AS DATE), s.market_code, s.shop_id, CAST(FROM_UTC_TIMESTAMP(e.event_at, m.timezone) AS DATE)
