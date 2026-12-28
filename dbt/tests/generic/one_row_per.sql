{#
  The one check of a critical table, in one query. It fails with a row for every key that

  - occurs more than once: a repeated row in a dimension multiplies every order that
    is joined to it, and one in a fact counts its amounts twice;
  - is empty, in full or in part: such a row is lost in every join;
  - has a row in which one of the columns in never_empty is empty. These are the columns
    totals are filtered by, such as the date, so the row would be missing from them.

  Use it on a model:

      data_tests:
        - one_row_per:
            arguments:
              key: [order_id]
              never_empty: [order_date]

  Which tables have it: the dimensions, the facts that carry orders and money, the two daily
  facts, and the overview tables of shops and buyers. In the others a failure would not
  change a total that people act on, or the SQL groups by the key already.
#}
{% test one_row_per(model, key, never_empty=[]) %}
SELECT
    {{ key | join(', ') }},
    COUNT(*) AS occurrences
FROM {{ model }}
GROUP BY {{ key | join(', ') }}
HAVING COUNT(*) > 1
{%- for column in key %}
    OR {{ column }} IS NULL
{%- endfor %}
{%- for column in never_empty %}
    OR COUNT({{ column }}) < COUNT(*)
{%- endfor %}
{% endtest %}
