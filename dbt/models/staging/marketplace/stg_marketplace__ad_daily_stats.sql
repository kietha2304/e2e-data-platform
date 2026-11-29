SELECT
    ad_id,
    stat_date,
    placement,
    impressions,
    clicks,
    spend,
    orders,
    items_sold,
    sales_amount,
    updated_at
FROM {{ source('silver_marketplace', 'ad_daily_stats') }}
WHERE NOT _is_deleted
