with orders as (
    select
        customer_id,
        count(*)                                                 as lifetime_orders,
        count_if(is_completed)                                   as completed_orders,
        sum(case when is_completed then order_amount else 0 end) as lifetime_revenue,
        min(order_date)                                          as first_order_date,
        max(order_date)                                          as last_order_date
    from {{ ref('fct_orders') }}
    group by customer_id
)

select
    c.customer_id,
    c.full_name,
    c.email,
    c.segment,
    c.country_name,
    c.region,
    c.customer_since,
    coalesce(o.lifetime_orders, 0)                as lifetime_orders,
    coalesce(o.completed_orders, 0)               as completed_orders,
    coalesce(o.lifetime_revenue, 0)               as lifetime_revenue,
    o.first_order_date,
    o.last_order_date,
    datediff(current_date(), o.last_order_date)   as days_since_last_order,
    case
        when o.customer_id is null                              then 'never ordered'
        when datediff(current_date(), o.last_order_date) > 60   then 'lapsed'
        when o.completed_orders >= 5                            then 'loyal'
        when o.completed_orders >= 2                            then 'repeat'
        else 'new'
    end                                           as lifecycle_stage
from {{ ref('dim_customers') }} as c
left join orders as o on o.customer_id = c.customer_id
