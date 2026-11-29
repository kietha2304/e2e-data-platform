SELECT
    wallet_transaction_id,
    shop_id,
    transaction_type,
    amount,
    order_id,
    withdrawal_id,
    created_at
FROM {{ source('silver_marketplace', 'shop_wallet_transactions') }}
WHERE NOT _is_deleted
