-- Requests to the marketplace's support team per market, week, who asked and what about.
SELECT
    market_code,
    CAST(DATE_TRUNC('week', open_date) AS DATE) AS week_start,
    requester_type,
    ticket_category,
    COUNT(*) AS tickets,
    COUNT_IF(is_resolved) AS resolved_tickets,
    ROUND(AVG(hours_to_first_response), 2) AS average_hours_to_first_response,
    ROUND(AVG(hours_to_resolution), 2) AS average_hours_to_resolution,
    ROUND(AVG(satisfaction_score), 2) AS average_satisfaction
FROM {{ ref('fct_support_tickets') }}
GROUP BY market_code, CAST(DATE_TRUNC('week', open_date) AS DATE), requester_type, ticket_category
ORDER BY 1, 2, 3, 4
