{{ config(partition_by=['months(change_date)']) }}

-- One row per change of an order's status.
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
    ROUND(
        (UNIX_TIMESTAMP(h.changed_at) - UNIX_TIMESTAMP(LAG(h.changed_at) OVER (PARTITION BY h.order_id ORDER BY h.changed_at, h.status_change_id))) / 3600,
        1
    ) AS hours_since_previous_status
FROM {{ ref('stg_marketplace__order_status_history') }} AS h
INNER JOIN {{ ref('fct_orders') }} AS o ON o.order_id = h.order_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = o.market_code
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(h.changed_at, m.timezone) AS DATE)) AS DATE), o.market_code, o.shop_id, CAST(FROM_UTC_TIMESTAMP(h.changed_at, m.timezone) AS DATE)
