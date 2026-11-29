SELECT
    order_item_id,
    order_id,
    product_id,
    variant_id,
    quantity,
    original_price,
    unit_price,
    price_source,
    campaign_id,
    ad_click_id,
    live_session_id,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'order_items') }}
WHERE NOT _is_deleted
