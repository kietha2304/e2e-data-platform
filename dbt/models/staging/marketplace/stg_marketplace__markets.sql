SELECT
    market_code,
    name,
    currency_code,
    timezone,
    vat_rate,
    launched_on
FROM {{ source('silver_marketplace', 'markets') }}
WHERE NOT _is_deleted
