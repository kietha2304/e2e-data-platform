-- One row per calendar day, from before the oldest customer signed up to two
-- months ahead.
WITH days AS (
    SELECT EXPLODE(SEQUENCE(DATE '2022-01-01', DATE_ADD(CURRENT_DATE(), 60), INTERVAL 1 DAY)) AS date_day
)

SELECT
    date_day,
    YEAR(date_day) AS year,
    QUARTER(date_day) AS quarter,
    MONTH(date_day) AS month,
    DATE_FORMAT(date_day, 'MMMM') AS month_name,
    CAST(DATE_TRUNC('month', date_day) AS DATE) AS month_start,
    CAST(DATE_TRUNC('week', date_day) AS DATE) AS week_start,
    -- 1 is Monday, 7 is Sunday.
    WEEKDAY(date_day) + 1 AS day_of_week,
    DATE_FORMAT(date_day, 'EEEE') AS day_name,
    WEEKDAY(date_day) >= 5 AS is_weekend
FROM days
