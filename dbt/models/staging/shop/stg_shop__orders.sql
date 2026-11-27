SELECT
    order_id,
    customer_id,
    shipping_address_id,
    promotion_id,
    channel,
    status AS order_status,
    currency,
    subtotal_amount,
    discount_amount,
    shipping_amount,
    tax_amount,
    total_amount,
    ordered_at,
    CAST(ordered_at AS DATE) AS order_date,
    -- An order counts as a sale once it has been paid for and not cancelled.
    status IN ('paid', 'shipped', 'delivered') AS is_completed
FROM {{ source('silver_shop', 'orders') }}
WHERE NOT _is_deleted
