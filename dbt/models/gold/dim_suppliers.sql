SELECT
    s.supplier_id,
    s.supplier_name,
    s.contact_email,
    s.country_code,
    k.country_name,
    k.region,
    s.lead_time_days,
    s.payment_terms_days,
    s.is_active
FROM {{ ref('stg_shop__suppliers') }} AS s
LEFT JOIN {{ ref('stg_shop__countries') }} AS k
    ON k.country_code = s.country_code
