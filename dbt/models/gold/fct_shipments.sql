{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='shipment_id',
    partition_by=['months(shipment_date)'],
    post_hook="{{ delete_rows_deleted_at_source('shipments', 'shipment_id') }}"
) }}

WITH
{% if is_incremental() %}
changed AS (
    SELECT shipment_id FROM {{ source('silver_shop', 'shipments') }} WHERE {{ changed_since_last_run() }}
),
{% endif %}

shipments AS (
    SELECT * FROM {{ ref('stg_shop__shipments') }}
    {{ only_changed('shipment_id') }}
)

SELECT
    shipment_id,
    order_id,
    warehouse_id,
    carrier_id,
    shipment_status,
    shipping_cost,
    requested_at,
    CAST(requested_at AS DATE) AS shipment_date,
    shipped_at,
    promised_delivery_date,
    delivered_at,
    ROUND((UNIX_TIMESTAMP(shipped_at) - UNIX_TIMESTAMP(requested_at)) / 86400, 2) AS days_to_ship,
    ROUND((UNIX_TIMESTAMP(delivered_at) - UNIX_TIMESTAMP(shipped_at)) / 86400, 2) AS days_in_transit,
    delivered_at IS NOT NULL AS is_delivered,
    -- Known once the parcel has arrived.
    CASE WHEN delivered_at IS NOT NULL THEN CAST(delivered_at AS DATE) <= promised_delivery_date END AS is_on_time,
    -- Late if it arrived after the promised date, or has not arrived and the date has passed.
    COALESCE(CAST(delivered_at AS DATE), CURRENT_DATE()) > promised_delivery_date AS is_late,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM shipments
