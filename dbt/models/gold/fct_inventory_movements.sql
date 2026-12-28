{{ config(materialized='incremental', incremental_strategy='insert_overwrite', on_schema_change='append_new_columns', partition_by=['months(movement_date)']) }}
{% set first_month = first_month_to_replace(
    [{'silver': 'inventory_movements', 'event': 'created_at'}],
    reference=['markets']
) %}

-- The stock ledger: one row per change of a variant's stock.
SELECT
    mv.movement_id,
    mv.variant_id,
    v.product_id,
    v.shop_id,
    mv.fulfilment_centre_id,
    mv.movement_type,
    mv.quantity,
    mv.order_item_id,
    CAST(FROM_UTC_TIMESTAMP(mv.created_at, COALESCE(m.timezone, 'UTC')) AS DATE) AS movement_date,
    mv.created_at AS moved_at,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('stg_marketplace__inventory_movements') }} AS mv
LEFT JOIN {{ ref('dim_variants') }} AS v ON v.variant_id = mv.variant_id
LEFT JOIN {{ ref('stg_marketplace__shops') }} AS s ON s.shop_id = v.shop_id
LEFT JOIN {{ ref('stg_marketplace__markets') }} AS m ON m.market_code = s.market_code
{{ events_from(first_month, 'mv.created_at') }}
{{ months_from(first_month, "CAST(FROM_UTC_TIMESTAMP(mv.created_at, COALESCE(m.timezone, 'UTC')) AS DATE)", prefix='AND') }}
ORDER BY TRUNC(movement_date, 'MM'), s.market_code, v.shop_id, movement_date
