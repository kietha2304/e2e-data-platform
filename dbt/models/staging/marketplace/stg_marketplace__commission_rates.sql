SELECT
    commission_rate_id,
    market_code,
    category_id,
    shop_type,
    rate,
    effective_from,
    effective_to
FROM {{ source('silver_marketplace', 'commission_rates') }}
WHERE NOT _is_deleted
