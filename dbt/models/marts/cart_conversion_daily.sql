SELECT
    cart_date,
    COUNT(*) AS carts,
    COUNT_IF(is_converted) AS converted_carts,
    COUNT_IF(is_abandoned) AS abandoned_carts,
    COUNT_IF(cart_status = 'open') AS open_carts,
    ROUND(COUNT_IF(is_converted) / COUNT(*), 4) AS cart_conversion_rate,
    ROUND(COUNT_IF(is_abandoned) / COUNT(*), 4) AS cart_abandonment_rate,
    SUM(CASE WHEN is_converted THEN cart_amount ELSE 0 END) AS converted_amount,
    SUM(CASE WHEN is_abandoned THEN cart_amount ELSE 0 END) AS abandoned_amount,
    ROUND(AVG(minutes_to_convert), 1) AS average_minutes_to_convert
FROM {{ ref('fct_carts') }}
GROUP BY cart_date
