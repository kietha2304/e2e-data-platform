SELECT
    affiliate_conversion_id,
    affiliate_id,
    order_id,
    order_item_id,
    commission_rate,
    commission_amount,
    status AS conversion_status,
    clicked_at,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'affiliate_conversions') }}
WHERE NOT _is_deleted
