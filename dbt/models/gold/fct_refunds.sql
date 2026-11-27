SELECT
    refund_id,
    payment_id,
    order_id,
    return_id,
    refund_reason,
    refund_status,
    amount,
    requested_at,
    refunded_at,
    CAST(refunded_at AS DATE) AS refund_date
FROM {{ ref('stg_shop__refunds') }}
