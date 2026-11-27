SELECT
    c.customer_id,
    c.email,
    c.full_name,
    c.phone,
    c.segment,
    c.signup_channel,
    c.marketing_opt_in,
    c.is_active,
    c.country_code,
    k.country_name,
    k.region,
    a.city,
    c.created_at AS customer_since,
    CAST(DATE_TRUNC('month', c.created_at) AS DATE) AS signup_month
FROM {{ ref('stg_shop__customers') }} AS c
LEFT JOIN {{ ref('stg_shop__countries') }} AS k
    ON k.country_code = c.country_code
LEFT JOIN {{ ref('stg_shop__customer_addresses') }} AS a
    ON a.customer_id = c.customer_id AND a.is_default
