{#
  Helpers for the large facts, which are updated in place instead of being
  rebuilt: each run recomputes only the rows whose inputs changed and merges
  them into the table.

  A fact stamps every row it writes with _refreshed_at. The next run asks each
  silver table it reads for the rows changed since then. In the pipelines a
  silver build and a dbt run never overlap, because they share one Airflow pool
  slot, so "since then" would be exact. The three minutes of overlap cover a run
  started by hand while a silver build was still committing. Keep it short:
  whatever falls inside it is merged twice, and on a new install gold is built
  only minutes after silver, so a long overlap makes the second run merge
  every row again.
#}

{# A condition on a silver table: the row changed since this model last ran. #}
{% macro changed_since_last_run() -%}
    _silver_updated_at > (SELECT MAX(_refreshed_at) - INTERVAL 3 MINUTES FROM {{ this }})
{%- endmacro %}

{# A filter that keeps only the keys collected in the model's `changed` CTE. #}
{% macro only_changed(key, prefix='WHERE') -%}
    {% if is_incremental() %}{{ prefix }} {{ key }} IN (SELECT {{ key }} FROM changed){% endif %}
{%- endmacro %}

{#
  A merge adds and updates rows but cannot remove them. Run after the merge,
  this takes out the rows whose source row has since been deleted.
#}
{% macro delete_rows_deleted_at_source(source_table, key) -%}
    DELETE FROM {{ this }}
    WHERE {{ key }} IN (SELECT {{ key }} FROM {{ source('silver_marketplace', source_table) }} WHERE _is_deleted)
{%- endmacro %}
