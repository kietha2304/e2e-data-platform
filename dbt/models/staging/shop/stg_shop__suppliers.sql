SELECT
    supplier_id,
    name AS supplier_name,
    contact_email,
    country_code,
    lead_time_days,
    payment_terms_days,
    is_active,
    created_at
FROM {{ source('silver_shop', 'suppliers') }}
WHERE NOT _is_deleted
