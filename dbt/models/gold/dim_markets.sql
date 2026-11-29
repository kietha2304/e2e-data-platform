SELECT
    m.market_code,
    m.name AS market_name,
    m.currency_code,
    m.timezone,
    m.vat_rate,
    m.launched_on,
    r.usd_rate AS latest_usd_rate
FROM {{ ref('stg_marketplace__markets') }} AS m
LEFT JOIN (
    SELECT currency_code, MAX_BY(usd_rate, date_day) AS usd_rate
    FROM {{ ref('dim_exchange_rates') }}
    GROUP BY currency_code
) AS r ON r.currency_code = m.currency_code
ORDER BY m.market_code
