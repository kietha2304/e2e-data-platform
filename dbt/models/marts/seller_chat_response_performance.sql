{{ config(tags=['daily']) }}

-- How shops answer buyers' chats per market, kind of shop and month.
SELECT
    c.market_code,
    CAST(DATE_TRUNC('month', c.chat_date) AS DATE) AS month_start,
    s.shop_type,
    COUNT(*) AS chats,
    COUNT_IF(c.is_answered) AS chats_answered,
    COUNT_IF(c.is_answered_in_time) AS chats_answered_in_time,
    ROUND(COUNT_IF(c.is_answered_in_time) / NULLIF(COUNT(*), 0), 4) AS response_rate,
    ROUND(AVG(c.first_response_minutes), 1) AS average_first_response_minutes,
    ROUND(PERCENTILE_APPROX(c.first_response_minutes, 0.5), 1) AS median_first_response_minutes,
    ROUND(COUNT_IF(c.is_auto_replied) / NULLIF(COUNT(*), 0), 4) AS auto_reply_share,
    ROUND(COUNT_IF(c.is_pre_sale) / NULLIF(COUNT(*), 0), 4) AS pre_sale_share
FROM {{ ref('fct_chats') }} AS c
LEFT JOIN {{ ref('dim_shops') }} AS s ON s.shop_id = c.shop_id
GROUP BY c.market_code, CAST(DATE_TRUNC('month', c.chat_date) AS DATE), s.shop_type
ORDER BY c.market_code, month_start, s.shop_type
