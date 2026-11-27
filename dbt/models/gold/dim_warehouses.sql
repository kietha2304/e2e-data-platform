SELECT
    w.warehouse_id,
    w.warehouse_code,
    w.warehouse_name,
    w.city,
    w.country_code,
    k.country_name,
    k.region,
    w.is_active
FROM {{ ref('stg_shop__warehouses') }} AS w
LEFT JOIN {{ ref('stg_shop__countries') }} AS k
    ON k.country_code = w.country_code
