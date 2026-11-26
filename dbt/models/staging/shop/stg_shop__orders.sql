select
    order_id,
    customer_id,
    status                   as order_status,
    currency,
    total_amount             as order_amount,
    ordered_at,
    cast(ordered_at as date) as order_date,
    -- An order counts as a sale once it has been paid for and not cancelled.
    status in ('paid', 'shipped', 'delivered') as is_completed
from {{ source('silver_shop', 'orders') }}
where not _is_deleted
