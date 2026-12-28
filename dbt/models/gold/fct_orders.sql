{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(order_date)']) }}
{% set first_month = first_month_to_replace(
    [{'silver': 'orders', 'event': 'ordered_at'},
     {'silver': 'order_items', 'through': 'orders', 'key': 'order_id', 'event': 'ordered_at'},
     {'silver': 'refunds', 'through': 'orders', 'key': 'order_id', 'event': 'ordered_at'},
     {'silver': 'order_settlements', 'through': 'orders', 'key': 'order_id', 'event': 'ordered_at'},
     {'silver': 'checkouts', 'through': 'orders', 'key': 'checkout_id', 'event': 'ordered_at'},
     {'silver': 'exchange_rates', 'event': 'rate_date'}],
    reference=['markets', 'payment_methods']
) %}

-- One row per order: what one buyer bought from one shop in one checkout.
WITH items AS (
    SELECT
        order_id,
        COUNT(*) AS item_count,
        SUM(quantity) AS total_quantity
    FROM {{ ref('stg_marketplace__order_items') }}
    GROUP BY order_id
),

refunds AS (
    SELECT order_id, SUM(amount) AS refunded_amount
    FROM {{ ref('stg_marketplace__refunds') }}
    WHERE refund_status = 'completed'
    GROUP BY order_id
),

-- A buyer's first order that was actually a sale.
first_orders AS (
    SELECT user_id, MIN(order_id) AS first_order_id
    FROM {{ ref('stg_marketplace__orders') }}
    WHERE NOT (order_status = 'unpaid' OR COALESCE(cancel_reason, '') = 'payment_timeout')
    GROUP BY user_id
)

SELECT
    o.order_id,
    o.order_sn,
    o.checkout_id,
    o.user_id,
    o.shop_id,
    o.market_code,
    o.currency_code,
    o.logistics_channel_id,
    c.payment_method_id,
    pm.method_type AS payment_method_type,
    c.platform,
    o.source AS order_source,
    o.order_status,
    -- A prepaid order the buyer never paid for was never a sale.
    NOT (o.order_status = 'unpaid' OR COALESCE(o.cancel_reason, '') = 'payment_timeout') AS is_confirmed,
    o.order_status = 'cancelled' AS is_cancelled,
    o.order_status = 'completed' AS is_completed,
    o.cancel_reason,
    o.cancelled_by,
    o.is_cod,
    o.order_id = f.first_order_id AS is_first_order,
    CAST(FROM_UTC_TIMESTAMP(o.ordered_at, m.timezone) AS DATE) AS order_date,
    o.ordered_at,
    COALESCE(i.item_count, 0) AS item_count,
    COALESCE(i.total_quantity, 0) AS total_quantity,
    o.items_amount,
    o.shop_voucher_amount,
    o.platform_voucher_amount,
    o.coins_redeemed_amount,
    o.shipping_fee,
    o.shipping_discount_amount,
    o.total_amount,
    COALESCE(r.refunded_amount, 0) AS refunded_amount,
    s.commission_fee,
    s.service_fee,
    s.transaction_fee,
    s.commission_fee + s.service_fee + s.transaction_fee AS platform_fee_amount,
    s.escrow_amount,
    x.usd_rate,
    ROUND(o.items_amount * x.usd_rate, 2) AS items_amount_usd,
    ROUND(o.total_amount * x.usd_rate, 2) AS total_amount_usd,
    ROUND((s.commission_fee + s.service_fee + s.transaction_fee) * x.usd_rate, 2) AS platform_fee_amount_usd,
    o.ship_by_at,
    o.paid_at,
    o.shipped_at,
    o.delivered_at,
    o.completed_at,
    o.cancelled_at,
    o.shipped_at > o.ship_by_at AS is_late_shipment,
    -- The seller's clock starts at payment, or at the order itself when the buyer pays on delivery.
    ROUND((UNIX_TIMESTAMP(o.shipped_at) - UNIX_TIMESTAMP(CASE WHEN o.is_cod THEN o.ordered_at ELSE o.paid_at END)) / 3600, 1) AS hours_to_ship,
    ROUND((UNIX_TIMESTAMP(o.delivered_at) - UNIX_TIMESTAMP(o.shipped_at)) / 3600, 1) AS hours_to_deliver,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('stg_marketplace__orders') }} AS o
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = o.market_code
LEFT JOIN {{ ref('stg_marketplace__checkouts') }} AS c ON c.checkout_id = o.checkout_id
LEFT JOIN {{ ref('stg_marketplace__payment_methods') }} AS pm ON pm.payment_method_id = c.payment_method_id
LEFT JOIN items AS i ON i.order_id = o.order_id
LEFT JOIN refunds AS r ON r.order_id = o.order_id
LEFT JOIN first_orders AS f ON f.user_id = o.user_id
LEFT JOIN {{ ref('stg_marketplace__order_settlements') }} AS s ON s.order_id = o.order_id
LEFT JOIN {{ ref('dim_exchange_rates') }} AS x
    ON x.currency_code = o.currency_code
    AND x.date_day = CAST(FROM_UTC_TIMESTAMP(o.ordered_at, m.timezone) AS DATE)
{{ events_from(first_month, 'o.ordered_at') }}
{{ months_from(first_month, 'CAST(FROM_UTC_TIMESTAMP(o.ordered_at, m.timezone) AS DATE)', prefix='AND') }}
ORDER BY TRUNC(order_date, 'MM'), o.market_code, o.shop_id, order_date
