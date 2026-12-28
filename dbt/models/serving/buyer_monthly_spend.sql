{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(order_month)']) }}
{% set first_month = first_month_to_replace(
    [{'fact': 'fct_orders', 'event': 'order_date'}]
) %}

-- What a buyer spent and saved per month.
SELECT
    user_id,
    CAST(DATE_TRUNC('month', order_date) AS DATE) AS order_month,
    CAST(COUNT(*) AS INT) AS orders,
    CAST(SUM(total_amount) AS DECIMAL(16, 2)) AS spent,
    CAST(SUM(shop_voucher_amount + platform_voucher_amount + coins_redeemed_amount + shipping_discount_amount) AS DECIMAL(16, 2)) AS saved,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('fct_orders') }}
WHERE is_confirmed AND NOT is_cancelled
{{ months_from(first_month, 'order_date', prefix='AND') }}
GROUP BY user_id, CAST(DATE_TRUNC('month', order_date) AS DATE)
ORDER BY order_month, user_id
