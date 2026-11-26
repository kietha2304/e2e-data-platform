with items as (
    select
        order_id,
        count(*)         as item_count,
        sum(quantity)    as total_quantity,
        sum(line_amount) as items_amount
    from {{ ref('stg_shop__order_items') }}
    group by order_id
),

payments as (
    select
        order_id,
        sum(case when payment_status = 'captured' then amount else 0 end) as paid_amount,
        sum(case when payment_status = 'refunded' then amount else 0 end) as refunded_amount,
        max_by(payment_method, paid_at)                                   as payment_method
    from {{ ref('stg_shop__payments') }}
    group by order_id
)

select
    o.order_id,
    o.customer_id,
    o.order_date,
    o.ordered_at,
    o.order_status,
    o.is_completed,
    o.currency,
    o.order_amount,
    coalesce(i.item_count, 0)      as item_count,
    coalesce(i.total_quantity, 0)  as total_quantity,
    coalesce(i.items_amount, 0)    as items_amount,
    coalesce(p.paid_amount, 0)     as paid_amount,
    coalesce(p.refunded_amount, 0) as refunded_amount,
    p.payment_method
from {{ ref('stg_shop__orders') }} as o
left join items as i on i.order_id = o.order_id
left join payments as p on p.order_id = o.order_id
