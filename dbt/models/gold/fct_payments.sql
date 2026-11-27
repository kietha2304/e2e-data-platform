{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='payment_id',
    partition_by=['months(payment_date)'],
    post_hook="{{ delete_rows_deleted_at_source('payments', 'payment_id') }}"
) }}

WITH
{% if is_incremental() %}
changed AS (
    SELECT payment_id FROM {{ source('silver_shop', 'payments') }} WHERE {{ changed_since_last_run() }}
    UNION
    SELECT payment_id FROM {{ source('silver_shop', 'refunds') }} WHERE {{ changed_since_last_run() }}
),
{% endif %}

payments AS (
    SELECT * FROM {{ ref('stg_shop__payments') }}
    {{ only_changed('payment_id') }}
),

refunds AS (
    SELECT
        payment_id,
        SUM(amount) AS refunded_amount
    FROM {{ ref('stg_shop__refunds') }}
    WHERE refund_status = 'completed'
    {{ only_changed('payment_id', prefix='AND') }}
    GROUP BY payment_id
)

SELECT
    p.payment_id,
    p.order_id,
    p.payment_method,
    p.payment_status,
    p.payment_status <> 'failed' AS is_successful,
    p.amount,
    COALESCE(r.refunded_amount, 0) AS refunded_amount,
    CASE WHEN p.payment_status <> 'failed' THEN p.amount ELSE 0 END
        - COALESCE(r.refunded_amount, 0) AS net_amount,
    p.attempted_at,
    CAST(p.attempted_at AS DATE) AS payment_date,
    p.paid_at,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM payments AS p
LEFT JOIN refunds AS r ON r.payment_id = p.payment_id
