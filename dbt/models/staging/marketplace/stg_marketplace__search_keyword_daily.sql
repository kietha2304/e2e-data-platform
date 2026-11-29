SELECT
    market_code,
    search_date,
    keyword,
    searches,
    result_clicks,
    updated_at
FROM {{ source('silver_marketplace', 'search_keyword_daily') }}
WHERE NOT _is_deleted
