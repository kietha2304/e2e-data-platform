select
    country_code,
    name   as country_name,
    region
from {{ source('silver_shop', 'countries') }}
where not _is_deleted
