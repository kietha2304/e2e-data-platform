SELECT
    customer_id,
    LOWER(email) AS email,
    full_name,
    phone,
    country_code,
    segment,
    signup_channel,
    marketing_opt_in,
    is_active,
    created_at,
    updated_at
FROM {{ source('silver_shop', 'customers') }}
WHERE NOT _is_deleted
