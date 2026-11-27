SELECT
    country_code,
    name AS country_name,
    region,
    tax_rate
FROM {{ source('silver_shop', 'countries') }}
WHERE NOT _is_deleted
