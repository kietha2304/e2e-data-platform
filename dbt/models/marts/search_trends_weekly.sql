-- The most searched terms per market and week.
WITH weekly AS (
    SELECT
        market_code,
        CAST(DATE_TRUNC('week', search_date) AS DATE) AS week_start,
        keyword,
        SUM(searches) AS searches,
        SUM(result_clicks) AS result_clicks
    FROM {{ ref('fct_search_keywords_daily') }}
    GROUP BY market_code, CAST(DATE_TRUNC('week', search_date) AS DATE), keyword
)

SELECT
    market_code,
    week_start,
    keyword,
    searches,
    result_clicks,
    ROUND(result_clicks / NULLIF(searches, 0), 4) AS click_rate,
    RANK() OVER (PARTITION BY market_code, week_start ORDER BY searches DESC) AS search_rank
FROM weekly
ORDER BY market_code, week_start, search_rank
