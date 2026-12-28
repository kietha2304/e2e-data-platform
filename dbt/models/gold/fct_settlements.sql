{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(release_date)']) }}
{% set first_month = first_month_to_replace(
    [{'silver': 'order_settlements', 'event': 'released_at'},
     {'silver': 'exchange_rates', 'event': 'rate_date'}],
    reference=['markets']
) %}

-- One row per completed order: how its money was divided between the shop and the platform.
SELECT
    s.settlement_id,
    s.order_id,
    s.shop_id,
    sh.market_code,
    s.currency_code,
    CAST(FROM_UTC_TIMESTAMP(s.released_at, m.timezone) AS DATE) AS release_date,
    s.released_at,
    s.items_amount,
    s.shop_voucher_amount,
    s.refund_amount,
    s.commission_fee,
    s.service_fee,
    s.transaction_fee,
    s.commission_fee + s.service_fee + s.transaction_fee AS platform_fee_amount,
    s.shipping_fee_paid_by_buyer,
    s.shipping_rebate_from_platform,
    s.actual_shipping_cost,
    s.escrow_amount,
    x.usd_rate,
    ROUND(s.items_amount * x.usd_rate, 2) AS items_amount_usd,
    ROUND((s.commission_fee + s.service_fee + s.transaction_fee) * x.usd_rate, 2) AS platform_fee_amount_usd,
    ROUND(s.commission_fee * x.usd_rate, 2) AS commission_fee_usd,
    ROUND(s.service_fee * x.usd_rate, 2) AS service_fee_usd,
    ROUND(s.transaction_fee * x.usd_rate, 2) AS transaction_fee_usd,
    ROUND(s.escrow_amount * x.usd_rate, 2) AS escrow_amount_usd,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('stg_marketplace__order_settlements') }} AS s
INNER JOIN {{ ref('stg_marketplace__shops') }} AS sh ON sh.shop_id = s.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = sh.market_code
LEFT JOIN {{ ref('dim_exchange_rates') }} AS x
    ON x.currency_code = s.currency_code
    AND x.date_day = CAST(FROM_UTC_TIMESTAMP(s.released_at, m.timezone) AS DATE)
{{ events_from(first_month, 's.released_at') }}
{{ months_from(first_month, 'CAST(FROM_UTC_TIMESTAMP(s.released_at, m.timezone) AS DATE)', prefix='AND') }}
ORDER BY TRUNC(release_date, 'MM'), sh.market_code, s.shop_id, release_date
