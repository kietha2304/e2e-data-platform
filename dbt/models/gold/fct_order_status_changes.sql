{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(change_date)']) }}
{% set first_month = first_month_to_replace(
    [{'silver': 'order_status_history', 'event': 'changed_at'}],
    reference=['markets']
) %}

-- One row per change of an order's status.
WITH history AS (
    SELECT
        status_change_id,
        order_id,
        from_status,
        to_status,
        changed_at,
        -- Looks at the order's whole history, also where it began in an earlier month.
        LAG(changed_at) OVER (PARTITION BY order_id ORDER BY changed_at, status_change_id) AS previous_changed_at
    FROM {{ ref('stg_marketplace__order_status_history') }}
    {% if first_month %}
    WHERE order_id IN (
        SELECT order_id
        FROM {{ ref('stg_marketplace__order_status_history') }}
        {{ events_from(first_month, 'changed_at') }}
    )
    {% endif %}
)

SELECT
    h.status_change_id,
    h.order_id,
    o.user_id,
    o.shop_id,
    o.market_code,
    h.from_status,
    h.to_status,
    CAST(FROM_UTC_TIMESTAMP(h.changed_at, m.timezone) AS DATE) AS change_date,
    h.changed_at,
    ROUND((UNIX_TIMESTAMP(h.changed_at) - UNIX_TIMESTAMP(h.previous_changed_at)) / 3600, 1) AS hours_since_previous_status,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM history AS h
INNER JOIN {{ ref('fct_orders') }} AS o ON o.order_id = h.order_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = o.market_code
{{ months_from(first_month, 'CAST(FROM_UTC_TIMESTAMP(h.changed_at, m.timezone) AS DATE)') }}
ORDER BY TRUNC(change_date, 'MM'), o.market_code, o.shop_id, change_date
