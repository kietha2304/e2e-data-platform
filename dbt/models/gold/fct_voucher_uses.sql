{{ config(partition_by=['months(order_date)']) }}

-- One row per voucher used on an order.
SELECT
    ov.order_voucher_id,
    ov.order_id,
    ov.voucher_id,
    v.issuer_type,
    v.voucher_type,
    ov.funded_by,
    o.user_id,
    o.shop_id,
    o.market_code,
    o.currency_code,
    o.order_date,
    o.is_confirmed,
    o.is_cancelled,
    ov.discount_amount,
    ROUND(ov.discount_amount * o.usd_rate, 2) AS discount_amount_usd,
    o.items_amount AS order_items_amount,
    ROUND(o.items_amount * o.usd_rate, 2) AS order_items_amount_usd
FROM {{ ref('stg_marketplace__order_vouchers') }} AS ov
INNER JOIN {{ ref('fct_orders') }} AS o ON o.order_id = ov.order_id
LEFT JOIN {{ ref('stg_marketplace__vouchers') }} AS v ON v.voucher_id = ov.voucher_id
ORDER BY CAST(DATE_TRUNC('month', o.order_date) AS DATE), o.market_code, o.shop_id, o.order_date
