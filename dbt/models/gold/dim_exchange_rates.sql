-- The US dollar rate of every market currency on every day. A day the finance
-- system has not loaded yet takes the last rate before it, so that today's
-- orders can be converted too.
WITH days AS (
    SELECT d.date_day, m.currency_code
    FROM {{ ref('dim_dates') }} AS d
    CROSS JOIN (SELECT DISTINCT currency_code FROM {{ ref('stg_marketplace__markets') }}) AS m
    -- The markets' day starts 7 to 8 hours before the UTC day does.
    WHERE d.date_day <= DATE_ADD(CURRENT_DATE(), 1)
      AND d.date_day >= (SELECT MIN(rate_date) FROM {{ ref('stg_marketplace__exchange_rates') }})
)

SELECT
    d.date_day,
    d.currency_code,
    LAST_VALUE(r.usd_rate, TRUE) OVER (
        PARTITION BY d.currency_code ORDER BY d.date_day ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS usd_rate,
    r.usd_rate IS NULL AS is_carried_forward
FROM days AS d
LEFT JOIN {{ ref('stg_marketplace__exchange_rates') }} AS r
    ON r.currency_code = d.currency_code AND r.rate_date = d.date_day
ORDER BY d.currency_code, d.date_day
