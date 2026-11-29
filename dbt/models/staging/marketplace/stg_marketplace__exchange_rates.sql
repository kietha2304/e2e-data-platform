SELECT
    currency_code,
    rate_date,
    usd_rate
FROM {{ source('silver_marketplace', 'exchange_rates') }}
WHERE NOT _is_deleted
