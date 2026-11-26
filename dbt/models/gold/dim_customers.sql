select
    c.customer_id,
    c.email,
    c.full_name,
    c.segment,
    c.is_active,
    c.country_code,
    co.country_name,
    co.region,
    c.created_at as customer_since
from {{ ref('stg_shop__customers') }} as c
left join {{ ref('stg_shop__countries') }} as co
    on co.country_code = c.country_code
