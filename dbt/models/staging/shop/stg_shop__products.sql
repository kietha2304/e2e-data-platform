select
    product_id,
    sku,
    name       as product_name,
    category,
    unit_price as list_price,
    is_active
from {{ source('silver_shop', 'products') }}
where not _is_deleted
