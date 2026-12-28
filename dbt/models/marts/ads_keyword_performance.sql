{{ config(tags=['daily']) }}

-- Paid clicks per market, keyword and month, next to how often buyers searched the term.
WITH clicks AS (
    SELECT
        c.market_code,
        CAST(DATE_TRUNC('month', c.click_date) AS DATE) AS month_start,
        k.keyword,
        COUNT(DISTINCT c.shop_id) AS advertisers,
        COUNT(*) AS clicks,
        SUM(c.cost * x.usd_rate) AS spend_usd
    FROM {{ ref('fct_ad_clicks') }} AS c
    INNER JOIN {{ ref('dim_ad_keywords') }} AS k ON k.ad_keyword_id = c.ad_keyword_id
    INNER JOIN {{ ref('dim_markets') }} AS m ON m.market_code = c.market_code
    LEFT JOIN {{ ref('dim_exchange_rates') }} AS x ON x.currency_code = m.currency_code AND x.date_day = c.click_date
    GROUP BY c.market_code, CAST(DATE_TRUNC('month', c.click_date) AS DATE), k.keyword
),

searched AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('month', search_date) AS DATE) AS month_start,
        keyword,
        SUM(searches) AS searches,
        SUM(result_clicks) AS result_clicks
    FROM {{ ref('fct_search_keywords_daily') }}
    GROUP BY market_code, CAST(DATE_TRUNC('month', search_date) AS DATE), keyword
)

SELECT
    c.market_code,
    c.month_start,
    c.keyword,
    c.advertisers,
    c.clicks,
    ROUND(c.spend_usd, 2) AS spend_usd,
    ROUND(c.spend_usd / NULLIF(c.clicks, 0), 4) AS cost_per_click_usd,
    s.searches,
    s.result_clicks,
    ROUND(c.clicks / NULLIF(s.searches, 0), 4) AS ad_clicks_per_search
FROM clicks AS c
LEFT JOIN searched AS s ON s.market_code = c.market_code AND s.month_start = c.month_start AND s.keyword = c.keyword
ORDER BY c.market_code, c.month_start, c.keyword
