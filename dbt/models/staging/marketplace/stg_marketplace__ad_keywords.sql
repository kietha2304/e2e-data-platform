SELECT
    ad_keyword_id,
    ad_id,
    keyword,
    match_type,
    bid_amount,
    status AS keyword_status,
    created_at,
    updated_at
FROM {{ source('silver_marketplace', 'ad_keywords') }}
WHERE NOT _is_deleted
