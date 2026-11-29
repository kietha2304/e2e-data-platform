-- What buyers searched for, per market and day.
SELECT
    market_code,
    search_date,
    keyword,
    searches,
    result_clicks,
    ROUND(result_clicks / NULLIF(searches, 0), 4) AS click_rate
FROM {{ ref('stg_marketplace__search_keyword_daily') }}
ORDER BY market_code, search_date, keyword
