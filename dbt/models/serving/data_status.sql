-- One row per market: the newest day the serving tables hold and the day their
-- history starts. The application reads this once a minute, so that no other
-- question has to look up what "today" is.
SELECT
    market_code,
    MAX(order_date) AS as_of_date,
    MIN(order_date) AS data_start_date,
    CURRENT_TIMESTAMP() AS refreshed_at
FROM {{ ref('fct_orders') }}
GROUP BY market_code
ORDER BY market_code
