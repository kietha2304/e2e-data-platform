{{ config(partition_by=['months(chat_date)']) }}

-- One row per conversation between a buyer and a shop.
SELECT
    c.conversation_id,
    c.user_id,
    c.shop_id,
    s.market_code,
    c.order_id,
    c.order_id IS NULL AS is_pre_sale,
    c.buyer_messages,
    c.shop_messages,
    c.shop_messages > 0 AS is_answered,
    c.is_auto_replied,
    c.first_response_seconds,
    ROUND(c.first_response_seconds / 60, 1) AS first_response_minutes,
    -- The marketplace counts a chat as answered in time when a person replies within 12 hours.
    COALESCE(c.first_response_seconds <= 12 * 3600, FALSE) AS is_answered_in_time,
    CAST(FROM_UTC_TIMESTAMP(c.started_at, m.timezone) AS DATE) AS chat_date,
    c.started_at,
    c.last_message_at
FROM {{ ref('stg_marketplace__chat_conversations') }} AS c
INNER JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = c.shop_id
INNER JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
ORDER BY CAST(DATE_TRUNC('month', CAST(FROM_UTC_TIMESTAMP(c.started_at, m.timezone) AS DATE)) AS DATE), s.market_code, c.shop_id, CAST(FROM_UTC_TIMESTAMP(c.started_at, m.timezone) AS DATE)
