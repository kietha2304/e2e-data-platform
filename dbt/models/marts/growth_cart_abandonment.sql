{{ config(tags=['daily']) }}

-- What became of the carts started per market, platform and month.
SELECT
    c.market_code,
    CAST(DATE_TRUNC('month', c.cart_date) AS DATE) AS month_start,
    c.platform,
    COUNT(*) AS carts,
    COUNT_IF(c.is_checked_out) AS checked_out,
    COUNT_IF(c.is_abandoned) AS abandoned,
    COUNT_IF(NOT c.is_checked_out AND NOT c.is_abandoned) AS still_active,
    ROUND(COUNT_IF(c.is_checked_out) / NULLIF(COUNT(*), 0), 4) AS checkout_rate,
    ROUND(COUNT_IF(c.is_abandoned) / NULLIF(COUNT(*), 0), 4) AS abandonment_rate,
    ROUND(SUM(CASE WHEN c.is_abandoned THEN c.cart_value * x.usd_rate ELSE 0 END), 2) AS abandoned_value_usd,
    ROUND(SUM(CASE WHEN c.is_abandoned THEN c.cart_value * x.usd_rate END) / NULLIF(COUNT_IF(c.is_abandoned), 0), 2) AS average_abandoned_value_usd
FROM {{ ref('fct_carts') }} AS c
LEFT JOIN {{ ref('dim_exchange_rates') }} AS x ON x.currency_code = c.currency_code AND x.date_day = c.cart_date
GROUP BY c.market_code, CAST(DATE_TRUNC('month', c.cart_date) AS DATE), c.platform
ORDER BY c.market_code, month_start, c.platform
