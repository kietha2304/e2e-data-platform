{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='movement_id',
    partition_by=['months(movement_date)']
) }}

SELECT
    movement_id,
    product_id,
    warehouse_id,
    movement_type,
    quantity,
    GREATEST(quantity, 0) AS quantity_in,
    GREATEST(-quantity, 0) AS quantity_out,
    order_item_id,
    purchase_order_item_id,
    moved_at,
    CAST(moved_at AS DATE) AS movement_date,
    CURRENT_TIMESTAMP() AS _refreshed_at
FROM {{ ref('stg_shop__inventory_movements') }}
{% if is_incremental() %}
WHERE movement_id IN (
    SELECT movement_id FROM {{ source('silver_shop', 'inventory_movements') }} WHERE {{ changed_since_last_run() }}
)
{% endif %}
