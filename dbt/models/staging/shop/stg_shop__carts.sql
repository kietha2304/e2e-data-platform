-- Carts are purged from the source after 30 days. They are kept here, flagged,
-- because cart conversion is measured over a longer time than that.
SELECT
    cart_id,
    customer_id,
    status AS cart_status,
    channel,
    order_id,
    created_at,
    updated_at,
    _is_deleted AS is_purged,
    CASE WHEN _is_deleted THEN _source_changed_at END AS purged_at
FROM {{ source('silver_shop', 'carts') }}
