{{ config(severity='warn') }}
{#
  Looks at the SQL of every model, not at data, for mistakes that give correct tables but
  slow or unsafe runs. One row per mistake. Runs with the nightly checks.

  - A time zone conversion or DATE_TRUNC in the final ORDER BY is worked out again for every
    comparison of two rows. It made fct_order_status_changes four times slower.
    Sort by a date column or TRUNC(<date>, 'MM').
  - An incremental table that is not partitioned by month loses its older months when
    its last ones are replaced.
  - No model reads from a mart. SQL that two marts need belongs in gold.
  - A serving model is about one shop or one buyer: its name starts with shop_ or buyer_, and
    it has the column that says whose row it is, shop_id or user_id, and is sorted by it.
#}
{%- set mistakes = [] -%}
{%- if execute -%}
    {%- for node in graph.nodes.values() if node.resource_type == 'model' and node.config.materialized != 'ephemeral' -%}
        {%- set parts = (node.raw_code | upper).split('ORDER BY') -%}
        {%- if parts | length == 1 -%}
            {%- do mistakes.append([node.name, 'does not end with ORDER BY']) -%}
        {%- elif '_UTC_TIMESTAMP' in parts[-1] or 'DATE_TRUNC' in parts[-1] -%}
            {%- do mistakes.append([node.name, 'sorts by a calculated time']) -%}
        {%- endif -%}
        {%- if node.config.materialized == 'incremental' and 'months(' not in (node.config.partition_by or []) | join(' ') -%}
            {%- do mistakes.append([node.name, 'is incremental without a partition per month']) -%}
        {%- endif -%}
        {%- for parent in node.depends_on.nodes if parent in graph.nodes and graph.nodes[parent].schema == 'marts' -%}
            {%- do mistakes.append([node.name, 'reads from the mart ' ~ graph.nodes[parent].name]) -%}
        {%- endfor -%}
        {%- if node.schema == 'serving' -%}
            {%- set identity = {'shop': 'shop_id', 'buyer': 'user_id'}.get(node.name.split('_')[0]) -%}
            {%- if not identity -%}
                {%- do mistakes.append([node.name, 'is in serving but its name does not start with shop_ or buyer_']) -%}
            {%- elif identity not in node.columns or identity | upper not in parts[-1] -%}
                {%- do mistakes.append([node.name, 'is in serving without ' ~ identity ~ ' among its columns and in its ORDER BY']) -%}
            {%- endif -%}
        {%- endif -%}
    {%- endfor -%}
{%- endif -%}
{%- for model_name, mistake in mistakes %}
SELECT '{{ model_name }}' AS model, '{{ mistake }}' AS mistake
{% if not loop.last %}UNION ALL{% endif %}
{%- else %}
SELECT CAST(NULL AS STRING) AS model, CAST(NULL AS STRING) AS mistake WHERE FALSE
{%- endfor %}
