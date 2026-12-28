{{ config(tags=['daily']) }}

-- Who paid for delivery per market, service level and month of settlement: buyers, the platform, and what carriers charged.
SELECT
    f.market_code,
    CAST(DATE_TRUNC('month', f.release_date) AS DATE) AS month_start,
    c.service_level,
    COUNT(*) AS settled_orders,
    ROUND(SUM(f.shipping_fee_paid_by_buyer * f.usd_rate), 2) AS paid_by_buyers_usd,
    ROUND(SUM(f.shipping_rebate_from_platform * f.usd_rate), 2) AS platform_rebate_usd,
    ROUND(SUM(f.actual_shipping_cost * f.usd_rate), 2) AS carrier_cost_usd,
    ROUND(SUM((f.shipping_fee_paid_by_buyer + f.shipping_rebate_from_platform - f.actual_shipping_cost) * f.usd_rate), 2) AS difference_usd,
    ROUND(SUM(f.shipping_rebate_from_platform * f.usd_rate) / NULLIF(SUM(f.actual_shipping_cost * f.usd_rate), 0), 4) AS platform_share_of_cost,
    ROUND(SUM(f.shipping_rebate_from_platform * f.usd_rate) / NULLIF(COUNT(*), 0), 2) AS rebate_per_order_usd
FROM {{ ref('fct_settlements') }} AS f
LEFT JOIN {{ ref('fct_orders') }} AS o ON o.order_id = f.order_id
LEFT JOIN {{ ref('dim_logistics_channels') }} AS c ON c.logistics_channel_id = o.logistics_channel_id
GROUP BY f.market_code, CAST(DATE_TRUNC('month', f.release_date) AS DATE), c.service_level
ORDER BY f.market_code, month_start, c.service_level
