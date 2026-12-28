{{ config(tags=['daily']) }}

-- Standard, preferred and mall shops per market and month: what they sold, what the platform earned from them, and how they served.
WITH activity AS (
    SELECT
        d.market_code,
        CAST(DATE_TRUNC('month', d.activity_date) AS DATE) AS month_start,
        COALESCE(s.shop_type, 'unknown') AS shop_type,
        COUNT(DISTINCT CASE WHEN d.orders > 0 THEN d.shop_id END) AS selling_shops,
        SUM(d.orders) AS orders,
        SUM(d.sales_amount_usd) AS gmv_usd,
        SUM(d.ad_spend_usd) AS ad_revenue_usd,
        SUM(d.chats) AS chats,
        SUM(d.chats_answered_in_time) AS chats_answered_in_time
    FROM {{ ref('fct_shop_daily') }} AS d
    LEFT JOIN {{ ref('dim_shops') }} AS s ON s.shop_id = d.shop_id
    GROUP BY d.market_code, CAST(DATE_TRUNC('month', d.activity_date) AS DATE), COALESCE(s.shop_type, 'unknown')
),

service AS (
    SELECT
        o.market_code,
        CAST(DATE_TRUNC('month', o.order_date) AS DATE) AS month_start,
        COALESCE(s.shop_type, 'unknown') AS shop_type,
        COUNT(*) AS confirmed_orders,
        COUNT_IF(o.shipped_at IS NOT NULL) AS shipped_orders,
        COUNT_IF(o.is_late_shipment) AS late_shipments,
        COUNT_IF(o.is_cancelled AND o.cancelled_by = 'seller') AS seller_cancellations
    FROM {{ ref('fct_orders') }} AS o
    LEFT JOIN {{ ref('dim_shops') }} AS s ON s.shop_id = o.shop_id
    WHERE o.is_confirmed
    GROUP BY o.market_code, CAST(DATE_TRUNC('month', o.order_date) AS DATE), COALESCE(s.shop_type, 'unknown')
),

fees AS (
    SELECT
        f.market_code,
        CAST(DATE_TRUNC('month', f.release_date) AS DATE) AS month_start,
        COALESCE(s.shop_type, 'unknown') AS shop_type,
        SUM(f.platform_fee_amount_usd) AS fee_revenue_usd
    FROM {{ ref('fct_settlements') }} AS f
    LEFT JOIN {{ ref('dim_shops') }} AS s ON s.shop_id = f.shop_id
    GROUP BY f.market_code, CAST(DATE_TRUNC('month', f.release_date) AS DATE), COALESCE(s.shop_type, 'unknown')
)

SELECT
    a.market_code,
    a.month_start,
    a.shop_type,
    a.selling_shops,
    a.orders,
    ROUND(a.gmv_usd, 2) AS gmv_usd,
    ROUND(a.gmv_usd / NULLIF(a.orders, 0), 2) AS average_order_value_usd,
    ROUND(COALESCE(f.fee_revenue_usd, 0), 2) AS fee_revenue_usd,
    ROUND(a.ad_revenue_usd, 2) AS ad_revenue_usd,
    ROUND(COALESCE(f.fee_revenue_usd, 0) + a.ad_revenue_usd, 2) AS revenue_usd,
    ROUND(v.late_shipments / NULLIF(v.shipped_orders, 0), 4) AS late_shipment_rate,
    ROUND(v.seller_cancellations / NULLIF(v.confirmed_orders, 0), 4) AS non_fulfilment_rate,
    ROUND(a.chats_answered_in_time / NULLIF(a.chats, 0), 4) AS chat_response_rate
FROM activity AS a
LEFT JOIN service AS v ON v.market_code = a.market_code AND v.month_start = a.month_start AND v.shop_type = a.shop_type
LEFT JOIN fees AS f ON f.market_code = a.market_code AND f.month_start = a.month_start AND f.shop_type = a.shop_type
ORDER BY a.market_code, a.month_start, a.shop_type
