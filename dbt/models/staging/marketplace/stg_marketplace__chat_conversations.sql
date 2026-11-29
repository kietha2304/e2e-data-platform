SELECT
    conversation_id,
    user_id,
    shop_id,
    order_id,
    buyer_messages,
    shop_messages,
    first_response_seconds,
    is_auto_replied,
    started_at,
    last_message_at,
    updated_at
FROM {{ source('silver_marketplace', 'chat_conversations') }}
WHERE NOT _is_deleted
