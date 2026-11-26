with sales as (
    select
        product_id,
        count(distinct order_id) as orders,
        sum(quantity)            as units_sold,
        sum(line_amount)         as revenue
    from {{ ref('fct_order_items') }}
    where is_completed
    group by product_id
)

select
    p.product_id,
    p.sku,
    p.product_name,
    p.category,
    p.list_price,
    coalesce(s.orders, 0)     as orders,
    coalesce(s.units_sold, 0) as units_sold,
    coalesce(s.revenue, 0)    as revenue,
    rank() over (partition by p.category order by coalesce(s.revenue, 0) desc) as revenue_rank_in_category
from {{ ref('dim_products') }} as p
left join sales as s on s.product_id = p.product_id
