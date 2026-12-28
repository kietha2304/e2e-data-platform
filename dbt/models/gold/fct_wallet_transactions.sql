{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(activity_date)']) }}
{% set first_month = first_month_to_replace(
    [{'silver': 'shop_wallet_transactions', 'event': 'created_at'}],
    reference=['markets']
) %}

-- One row per change of a seller's wallet.
SELECT
    w.wallet_transaction_id,
    w.shop_id,
    s.market_code,
    m.currency_code,
    w.transaction_type,
    w.amount,
    w.order_id,
    w.withdrawal_id,
    CAST(FROM_UTC_TIMESTAMP(w.created_at, m.timezone) AS DATE) AS activity_date,
    w.created_at AS transacted_at,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('stg_marketplace__shop_wallet_transactions') }} AS w
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = w.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
{{ events_from(first_month, 'w.created_at') }}
{{ months_from(first_month, 'CAST(FROM_UTC_TIMESTAMP(w.created_at, m.timezone) AS DATE)', prefix='AND') }}
ORDER BY TRUNC(activity_date, 'MM'), s.market_code, w.shop_id, activity_date
