-- Tickets by the week they were opened and what they were about.
SELECT
    CONCAT_WS('|', CAST(DATE_TRUNC('week', open_date) AS DATE), ticket_category) AS support_key,
    CAST(DATE_TRUNC('week', open_date) AS DATE) AS week_start,
    ticket_category,
    COUNT(*) AS tickets_opened,
    COUNT_IF(is_resolved) AS tickets_resolved,
    COUNT_IF(NOT is_resolved) AS tickets_open,
    ROUND(AVG(hours_to_first_response), 2) AS average_hours_to_first_response,
    ROUND(AVG(hours_to_resolution), 2) AS average_hours_to_resolution,
    COUNT(satisfaction_score) AS survey_responses,
    ROUND(AVG(satisfaction_score), 2) AS average_satisfaction
FROM {{ ref('fct_support_tickets') }}
GROUP BY 1, 2, 3
