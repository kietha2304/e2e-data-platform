{#
  The uniqueness test for a key made of several columns: fails with one row for
  every combination of the given columns that occurs more than once.

  GROUP BY puts NULLs in one group, so a key column that can be NULL (one that
  comes from a LEFT JOIN, say) counts as a value of its own instead of escaping
  the test, as it would in a comparison with =.

  Use it on a model:

      data_tests:
        - unique_combination:
            arguments:
              combination_of_columns: [shop_id, order_date]
#}
{% test unique_combination(model, combination_of_columns) %}
SELECT
    {{ combination_of_columns | join(', ') }},
    COUNT(*) AS occurrences
FROM {{ model }}
GROUP BY {{ combination_of_columns | join(', ') }}
HAVING COUNT(*) > 1
{% endtest %}
