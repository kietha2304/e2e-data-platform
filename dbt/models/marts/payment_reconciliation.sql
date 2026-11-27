SELECT
    CONCAT_WS('|', payment_date, payment_method) AS reconciliation_key,
    payment_date,
    payment_method,
    COUNT(*) AS payment_attempts,
    COUNT_IF(is_successful) AS successful_payments,
    COUNT_IF(NOT is_successful) AS failed_payments,
    ROUND(COUNT_IF(NOT is_successful) / COUNT(*), 4) AS payment_failure_rate,
    SUM(CASE WHEN is_successful THEN amount ELSE 0 END) AS captured_amount,
    SUM(refunded_amount) AS refunded_amount,
    SUM(net_amount) AS net_amount
FROM {{ ref('fct_payments') }}
GROUP BY payment_date, payment_method
