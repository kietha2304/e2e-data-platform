SELECT
    product_id,
    traffic_date,
    impressions,
    page_views,
    unique_visitors,
    add_to_carts,
    likes,
    updated_at
FROM {{ source('silver_marketplace', 'product_daily_traffic') }}
WHERE NOT _is_deleted
