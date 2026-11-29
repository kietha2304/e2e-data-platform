SELECT
    ad_click_id,
    ad_id,
    ad_keyword_id,
    user_id,
    placement,
    cost,
    clicked_at
FROM {{ source('silver_marketplace', 'ad_clicks') }}
WHERE NOT _is_deleted
