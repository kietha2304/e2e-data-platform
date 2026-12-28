{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(scan_date)']) }}
{% set first_month = first_month_to_replace(
    [{'silver': 'shipment_tracking_events', 'event': 'event_at'}],
    reference=['markets', 'logistics_channels']
) %}

-- One row per scan of a parcel on its way, as the carrier reports it.
WITH scans AS (
    SELECT
        tracking_event_id,
        shipment_id,
        event_code,
        location_city,
        event_at,
        -- Looks at all of the parcel's scans, also those in an earlier month.
        LAG(event_at) OVER (PARTITION BY shipment_id ORDER BY event_at, tracking_event_id) AS previous_event_at
    FROM {{ ref('stg_marketplace__shipment_tracking_events') }}
    {% if first_month %}
    WHERE shipment_id IN (
        SELECT shipment_id
        FROM {{ ref('stg_marketplace__shipment_tracking_events') }}
        {{ events_from(first_month, 'event_at') }}
    )
    {% endif %}
)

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
    ROUND((UNIX_TIMESTAMP(e.event_at) - UNIX_TIMESTAMP(e.previous_event_at)) / 3600, 1) AS hours_since_previous_scan,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM scans AS e
INNER JOIN {{ ref('fct_shipments') }} AS s ON s.shipment_id = e.shipment_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
{{ months_from(first_month, 'CAST(FROM_UTC_TIMESTAMP(e.event_at, m.timezone) AS DATE)') }}
ORDER BY TRUNC(scan_date, 'MM'), s.market_code, s.shop_id, scan_date
