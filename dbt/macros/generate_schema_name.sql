{#
  Use a model's configured schema exactly as written (gold, marts) instead of
  dbt's default of prefixing it with the target schema (gold_marts).
#}
{% macro generate_schema_name(custom_schema_name, node) -%}
  {%- if custom_schema_name is none -%}
    {{ target.schema }}
  {%- else -%}
    {{ custom_schema_name | trim }}
  {%- endif -%}
{%- endmacro %}
