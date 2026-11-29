SELECT
    ad_credit_transaction_id,
    shop_id,
    transaction_type,
    amount,
    created_at
FROM {{ source('silver_marketplace', 'ad_credit_transactions') }}
WHERE NOT _is_deleted
