select
    product_id,
    sku,
    product_name,
    category,
    list_price,
    is_active
from {{ ref('stg_shop__products') }}
