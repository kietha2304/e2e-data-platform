SELECT
    coin_transaction_id,
    user_id,
    transaction_type,
    coins,
    order_id,
    created_at
FROM {{ source('silver_marketplace', 'coin_transactions') }}
WHERE NOT _is_deleted
