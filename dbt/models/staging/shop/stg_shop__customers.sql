select
    customer_id,
    lower(email) as email,
    full_name,
    country_code,
    segment,
    is_active,
    created_at,
    updated_at
from {{ source('silver_shop', 'customers') }}
where not _is_deleted
