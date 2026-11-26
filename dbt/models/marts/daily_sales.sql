select
    order_date,
    count(*)                                                   as orders,
    count_if(is_completed)                                     as completed_orders,
    count_if(order_status = 'cancelled')                       as cancelled_orders,
    count(distinct case when is_completed then customer_id end) as buying_customers,
    sum(case when is_completed then total_quantity else 0 end) as units_sold,
    sum(case when is_completed then order_amount else 0 end)   as revenue,
    round(
        sum(case when is_completed then order_amount else 0 end) / nullif(count_if(is_completed), 0),
        2
    )                                                          as average_order_value
from {{ ref('fct_orders') }}
group by order_date
