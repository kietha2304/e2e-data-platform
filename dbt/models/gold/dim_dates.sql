-- One row per calendar day, from before the oldest account was opened to two
-- months ahead, with the sale days a marketplace plans its year around.
WITH days AS (
    SELECT EXPLODE(SEQUENCE(DATE '2022-01-01', DATE_ADD(CURRENT_DATE(), 60), INTERVAL 1 DAY)) AS date_day
)

SELECT
    date_day,
    YEAR(date_day) AS year,
    QUARTER(date_day) AS quarter,
    CONCAT(YEAR(date_day), '-Q', QUARTER(date_day)) AS quarter_name,
    MONTH(date_day) AS month,
    DATE_FORMAT(date_day, 'MMMM') AS month_name,
    CAST(DATE_TRUNC('month', date_day) AS DATE) AS month_start,
    CAST(DATE_TRUNC('week', date_day) AS DATE) AS week_start,
    -- 1 is Monday, 7 is Sunday.
    WEEKDAY(date_day) + 1 AS day_of_week,
    DATE_FORMAT(date_day, 'EEEE') AS day_name,
    WEEKDAY(date_day) >= 5 AS is_weekend,
    -- 1.1, 2.2 and so on to 12.12.
    DAY(date_day) = MONTH(date_day) AS is_double_day,
    -- Salaries are paid mid-month and at month end in most of the markets.
    DAY(date_day) = 15 OR DAY(date_day) >= 25 AS is_payday_period
FROM days
ORDER BY date_day
