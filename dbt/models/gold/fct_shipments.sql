{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(ship_date)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_orders', 'event': 'order_date'},
     {'silver': 'shipments', 'event': 'created_at'},
     {'silver': 'shipment_tracking_events', 'through': 'shipments', 'key': 'shipment_id', 'event': 'created_at'}],
    reference=['markets', 'logistics_channels']
) %}

-- One row per parcel.
WITH scans AS (
    SELECT
        shipment_id,
        COUNT(*) AS scans,
        COUNT_IF(event_code = 'delivery_attempt_failed') AS failed_attempts
    FROM {{ ref('stg_marketplace__shipment_tracking_events') }}
    {{ events_from(first_month, 'event_at') }}
    GROUP BY shipment_id
)

SELECT
    s.shipment_id,
    s.order_id,
    o.user_id,
    o.shop_id,
    o.market_code,
    s.logistics_channel_id,
    c.carrier_name,
    c.service_level,
    s.tracking_number,
    s.shipment_status,
    s.shipment_status = 'delivered' AS is_delivered,
    s.shipment_status IN ('delivery_failed', 'returning', 'returned_to_sender') AS is_delivery_failed,
    s.handover_method,
    s.fulfilment_centre_id,
    o.is_cod,
    s.cod_amount,
    s.weight_grams,
    s.shipping_cost,
    ROUND(s.shipping_cost * o.usd_rate, 2) AS shipping_cost_usd,
    s.delivery_attempts,
    COALESCE(n.failed_attempts, 0) AS failed_delivery_scans,
    COALESCE(n.scans, 0) AS scans,
    CAST(FROM_UTC_TIMESTAMP(s.created_at, m.timezone) AS DATE) AS ship_date,
    s.created_at AS arranged_at,
    s.picked_up_at,
    s.delivered_at,
    o.is_late_shipment,
    ROUND((UNIX_TIMESTAMP(s.delivered_at) - UNIX_TIMESTAMP(s.picked_up_at)) / 86400, 2) AS days_in_transit,
    -- Against the slowest delivery the service promises.
    (UNIX_TIMESTAMP(s.delivered_at) - UNIX_TIMESTAMP(s.picked_up_at)) / 86400 <= c.max_days AS is_on_time,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('stg_marketplace__shipments') }} AS s
INNER JOIN {{ ref('fct_orders') }} AS o ON o.order_id = s.order_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = o.market_code
LEFT JOIN {{ ref('stg_marketplace__logistics_channels') }} AS c ON c.logistics_channel_id = s.logistics_channel_id
LEFT JOIN scans AS n ON n.shipment_id = s.shipment_id
{{ events_from(first_month, 's.created_at') }}
{{ months_from(first_month, 'CAST(FROM_UTC_TIMESTAMP(s.created_at, m.timezone) AS DATE)', prefix='AND') }}
ORDER BY TRUNC(ship_date, 'MM'), o.market_code, o.shop_id, ship_date
