select
    i.order_item_id,
    i.order_id,
    o.customer_id,
    i.product_id,
    o.order_date,
    o.order_status,
    o.is_completed,
    i.quantity,
    i.unit_price,
    i.line_amount
from {{ ref('stg_shop__order_items') }} as i
inner join {{ ref('stg_shop__orders') }} as o
    on o.order_id = i.order_id
