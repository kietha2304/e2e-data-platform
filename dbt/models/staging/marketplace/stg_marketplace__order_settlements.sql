SELECT
    settlement_id,
    order_id,
    shop_id,
    currency_code,
    items_amount,
    shop_voucher_amount,
    refund_amount,
    commission_fee,
    service_fee,
    transaction_fee,
    shipping_fee_paid_by_buyer,
    shipping_rebate_from_platform,
    actual_shipping_cost,
    escrow_amount,
    released_at,
    created_at
FROM {{ source('silver_marketplace', 'order_settlements') }}
WHERE NOT _is_deleted
