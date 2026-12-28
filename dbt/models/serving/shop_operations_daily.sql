{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(activity_date)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_orders', 'event': 'order_date'},
     {'silver': 'chat_conversations', 'event': 'started_at'},
     {'silver': 'returns', 'event': 'requested_at'}],
    reference=['markets']
) %}

-- How well a shop served its buyers per day: shipping on time, cancelling,
-- answering chats, and returns. Shipping is counted on the day the parcel was
-- handed over, chats and returns on the day they started, and cancellations
-- by the seller on the day the order was placed. A chat counts as answered
-- when a person at the shop replied within 12 hours.
WITH events AS (
    -- Orders placed, and those the seller then cancelled.
    SELECT
        shop_id,
        order_date AS activity_date,
        0 AS orders_shipped, 0 AS late_shipments, CAST(NULL AS DOUBLE) AS hours_to_ship,
        1 AS orders_placed, CAST(is_cancelled AND cancelled_by = 'seller' AS INT) AS cancelled_by_seller,
        0 AS chats, 0 AS chats_answered, CAST(NULL AS DOUBLE) AS first_response_minutes,
        0 AS returns_requested
    FROM {{ ref('fct_orders') }}
    WHERE is_confirmed
    {{ months_from(first_month, 'order_date', prefix='AND') }}

    UNION ALL

    -- Orders handed to the carrier.
    SELECT
        o.shop_id,
        CAST(FROM_UTC_TIMESTAMP(o.shipped_at, m.timezone) AS DATE),
        1, CAST(COALESCE(o.is_late_shipment, FALSE) AS INT), o.hours_to_ship,
        0, 0,
        0, 0, NULL,
        0
    FROM {{ ref('fct_orders') }} AS o
    INNER JOIN {{ ref('dim_markets') }} AS m ON m.market_code = o.market_code
    WHERE o.shipped_at IS NOT NULL
    {{ months_from(first_month, 'CAST(FROM_UTC_TIMESTAMP(o.shipped_at, m.timezone) AS DATE)', prefix='AND') }}

    UNION ALL

    SELECT
        shop_id,
        chat_date,
        0, 0, NULL,
        0, 0,
        1, CAST(is_answered_in_time AS INT), first_response_minutes,
        0
    FROM {{ ref('fct_chats') }}
    {{ months_from(first_month, 'chat_date') }}

    UNION ALL

    SELECT
        shop_id,
        request_date,
        0, 0, NULL,
        0, 0,
        0, 0, NULL,
        1
    FROM {{ ref('fct_returns') }}
    {{ months_from(first_month, 'request_date') }}
)

SELECT
    shop_id,
    activity_date,
    CAST(SUM(orders_shipped) AS INT) AS orders_shipped,
    CAST(SUM(late_shipments) AS INT) AS late_shipments,
    CAST(SUM(late_shipments) / NULLIF(SUM(orders_shipped), 0) AS DECIMAL(8, 4)) AS late_shipment_rate,
    CAST(AVG(hours_to_ship) AS DECIMAL(8, 1)) AS average_hours_to_ship,
    CAST(SUM(orders_placed) AS INT) AS orders_placed,
    CAST(SUM(cancelled_by_seller) AS INT) AS cancelled_by_seller,
    CAST(SUM(cancelled_by_seller) / NULLIF(SUM(orders_placed), 0) AS DECIMAL(8, 4)) AS non_fulfilment_rate,
    CAST(SUM(chats) AS INT) AS chats,
    CAST(SUM(chats_answered) AS INT) AS chats_answered,
    CAST(SUM(chats_answered) / NULLIF(SUM(chats), 0) AS DECIMAL(8, 4)) AS chat_response_rate,
    CAST(AVG(first_response_minutes) AS DECIMAL(8, 1)) AS average_first_response_minutes,
    CAST(SUM(returns_requested) AS INT) AS returns_requested,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM events
GROUP BY shop_id, activity_date
ORDER BY TRUNC(activity_date, 'MM'), shop_id, activity_date
