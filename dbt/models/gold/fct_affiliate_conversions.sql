-- One row per order line bought through an affiliate's link.
SELECT
    c.affiliate_conversion_id,
    c.affiliate_id,
    a.tier AS affiliate_tier,
    a.main_channel,
    c.order_id,
    c.order_item_id,
    i.shop_id,
    i.product_id,
    i.market_code,
    i.currency_code,
    i.order_date,
    c.conversion_status,
    i.line_amount,
    i.line_amount_usd,
    c.commission_rate,
    c.commission_amount,
    ROUND(c.commission_amount * i.usd_rate, 2) AS commission_amount_usd,
    c.clicked_at,
    c.created_at
FROM {{ ref('stg_marketplace__affiliate_conversions') }} AS c
INNER JOIN {{ ref('fct_order_items') }} AS i ON i.order_item_id = c.order_item_id
LEFT JOIN {{ ref('stg_marketplace__affiliates') }} AS a ON a.affiliate_id = c.affiliate_id
ORDER BY i.market_code, c.affiliate_id, c.created_at
