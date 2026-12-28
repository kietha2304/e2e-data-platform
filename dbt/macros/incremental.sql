{#
  Helpers for the largest tables: facts, and tables built on them. Instead of being
  rebuilt in full, such a table replaces its last months: from the earliest month that
  any change since its last run can have touched, up to now. Older months are not
  written again.

  The result is the same as a full rebuild. For that a model has to name
  everything its rows depend on (the inputs, copies and reference tables below).
  Deleted rows count as changed ones: silver keeps them and flags them. Values that
  never change after a row is created are not listed, such as the shop of an order or
  the market of a shop.

  Whole months are replaced, not single rows: a month is one partition, written in
  the same order as in a full build, so the layout described in dbt_project.yml is
  kept, and rows that were deleted at the source disappear with their month.

  How a model uses this:

    {{ config(materialized='incremental', incremental_strategy='insert_overwrite',
               on_schema_change='append_new_columns', partition_by=['months(<date>)']) }}
    {% set first_month = first_month_to_replace([...]) %}
    ... {{ events_from(first_month, '<time of the event>') }}  on the main table it reads
    ... {{ months_from(first_month, '<date column>') }}  on what it writes
    ... CURRENT_TIMESTAMP() AS _refreshed_at  on every row

  A change to the SQL of the model, or of any model it reads from, is noticed: the
  next run rebuilds every month (see logic_fingerprint). To force a full rebuild:
    make run-dbt ARGS="--full-refresh --select <model>"
#}

{#
  The first month to replace, as text ('2026-12-01'). None when the model has to
  build everything: the first time, with --full-refresh, or when the table was built
  by different SQL.

  inputs     What a row depends on, as a list of
               {'silver': table, 'event': column}
                   rows of this silver table that changed; the column gives their month
               {'silver': table, 'through': parent, 'key': column, 'event': column}
                   the same for a table whose rows belong to a row of `parent`, which
                   has the event column
               {'fact': model, 'event': column}
                   months another incremental fact has just replaced
  copies     Values copied from a dimension that can change there later, as a list of
               {'from': model, 'key': column, 'columns': [...], 'event': column}
             Finds the first row that no longer agrees with the dimension.
  reference  Small silver tables that hardly ever change. If one does, everything is
             rebuilt.

  It always reaches back three days from the last run, also when nothing changed. A
  fact drops a row whose parent has not arrived yet; this picks it up once the parent
  is there.

  In the pipelines a silver build and a dbt task never overlap, because a Spark job
  takes every slot of the Airflow pool they share. The three minutes of overlap below cover a run started by hand
  while a silver build was still committing.
#}
{% macro first_month_to_replace(inputs, copies=[], reference=[]) -%}
    {%- set last_run = none -%}
    {%- if execute and is_incremental() and split_by_month() and stored_fingerprint() == logic_fingerprint() -%}
        {%- set last_run = run_query('SELECT CAST(MAX(_refreshed_at) AS STRING) AS refreshed_at FROM ' ~ this).columns[0].values()[0] -%}
    {%- endif -%}
    {%- set since = "TIMESTAMP '" ~ (last_run or '1900-01-01') ~ "'" -%}
    {%- set changed = '_silver_updated_at > ' ~ since ~ ' - INTERVAL 3 MINUTES' -%}

    {%- set affected = [] -%}
    {%- for input in inputs -%}
        {%- if input.fact is defined -%}
            {%- do affected.append('SELECT MIN(CAST(' ~ input.event ~ ' AS TIMESTAMP)) AS event_at FROM ' ~ ref(input.fact) ~ ' WHERE _refreshed_at > ' ~ since) -%}
        {%- elif input.through is defined -%}
            {%- do affected.append('SELECT MIN(CAST(' ~ input.event ~ ' AS TIMESTAMP)) AS event_at FROM ' ~ source('silver_marketplace', input.through) ~ ' WHERE ' ~ input.key ~ ' IN (SELECT ' ~ input.key ~ ' FROM ' ~ source('silver_marketplace', input.silver) ~ ' WHERE ' ~ changed ~ ')') -%}
        {%- else -%}
            {%- do affected.append('SELECT MIN(CAST(' ~ input.event ~ ' AS TIMESTAMP)) AS event_at FROM ' ~ source('silver_marketplace', input.silver) ~ ' WHERE ' ~ changed) -%}
        {%- endif -%}
    {%- endfor -%}
    {%- for table in reference -%}
        {%- do affected.append("SELECT MIN(TIMESTAMP '1900-01-01') AS event_at FROM " ~ source('silver_marketplace', table) ~ ' WHERE ' ~ changed) -%}
    {%- endfor -%}
    {%- for copy in copies -%}
        {%- set differs = [] -%}
        {%- for column in copy.columns -%}
            {%- do differs.append('NOT (f.' ~ column ~ ' <=> d.' ~ column ~ ')') -%}
        {%- endfor -%}
        {%- do affected.append('SELECT MIN(CAST(f.' ~ copy.event ~ ' AS TIMESTAMP)) AS event_at FROM ' ~ this ~ ' AS f INNER JOIN ' ~ ref(copy['from']) ~ ' AS d ON d.' ~ copy.key ~ ' = f.' ~ copy.key ~ ' WHERE ' ~ differs | join(' OR ')) -%}
    {%- endfor -%}

    {%- if last_run is none -%}
        {{ return(none) }}
    {%- endif -%}
    {%- set query -%}
        SELECT CAST(CAST(DATE_TRUNC('month', LEAST(MIN(event_at), {{ since }} - INTERVAL 3 DAYS)) AS DATE) AS STRING) AS first_month
        FROM ({{ affected | join(' UNION ALL ') }})
    {%- endset -%}
    {%- set first_month = run_query(query).columns[0].values()[0] -%}
    {%- do log(this.identifier ~ ': replacing every month from ' ~ first_month, info=True) -%}
    {{ return(first_month) }}
{%- endmacro %}

{#
  Limits what a model reads to the events that can fall in the months it replaces.
  An event's date is in the market's time zone, all of them ahead of UTC, so the
  first hours of a month are still the day before in UTC.
#}
{% macro events_from(first_month, event_time, prefix='WHERE') -%}
    {% if first_month %}{{ prefix }} {{ event_time }} >= TIMESTAMP '{{ first_month }}' - INTERVAL 1 DAY{% endif %}
{%- endmacro %}

{# Limits what a model writes to those months, each of them complete. #}
{% macro months_from(first_month, date, prefix='WHERE') -%}
    {% if first_month %}{{ prefix }} {{ date }} >= DATE '{{ first_month }}'{% endif %}
{%- endmacro %}

{#
  Identifies the SQL that produces a model: a checksum over its file and the files
  of all the models it reads from, directly or not. Kept as a property of the table,
  so that a table built by older SQL is recognised and rebuilt in full.
#}
{% macro logic_fingerprint() -%}
    {%- set lineage = [model.unique_id] -%}
    {%- for node in lineage -%}
        {%- for parent in graph.nodes[node].depends_on.nodes if parent in graph.nodes and parent not in lineage -%}
            {%- do lineage.append(parent) -%}
        {%- endfor -%}
    {%- endfor -%}
    {%- set checksums = [] -%}
    {%- for node in lineage | sort -%}
        {%- do checksums.append(graph.nodes[node].checksum.checksum) -%}
    {%- endfor -%}
    {{ return(local_md5(checksums | join(' '))) }}
{%- endmacro %}

{#
  Whether the table in the lakehouse is partitioned. Replacing some months of one that is
  not would replace all of it, so such a table is written in full every time, until it is
  created again with --full-refresh.
#}
{% macro split_by_month() -%}
    {{ return('PARTITIONED BY' in run_query('SHOW CREATE TABLE ' ~ this).columns[0].values()[0]) }}
{%- endmacro %}

{# The fingerprint the table was last built in full with; some other text if it has none. #}
{% macro stored_fingerprint() -%}
    {{ return(run_query("SHOW TBLPROPERTIES " ~ this ~ " ('edp.logic')").columns[1].values()[0]) }}
{%- endmacro %}

{# Runs after every gold and serving model (dbt_project.yml); only an incremental one has something to store. #}
{% macro store_fingerprint() -%}
    {%- if execute and config.get('materialized') == 'incremental' and stored_fingerprint() != logic_fingerprint() -%}
        ALTER TABLE {{ this }} SET TBLPROPERTIES ('edp.logic' = '{{ logic_fingerprint() }}')
    {%- endif -%}
{%- endmacro %}
