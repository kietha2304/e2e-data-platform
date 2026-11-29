{{ config(tags=['daily']) }}

-- Each fulfilment centre: who stores stock there, how much, and the parcels it shipped in the last 30 days.
WITH today AS (
    SELECT market_code, MAX(order_date) AS as_of_date
    FROM {{ ref('fct_orders') }}
    GROUP BY market_code
),

stock AS (
    SELECT
        fulfilment_centre_id,
        COUNT(DISTINCT shop_id) AS shops,
        COUNT(DISTINCT variant_id) AS variants,
        SUM(quantity_on_hand) AS units_held,
        COUNT_IF(stock_status = 'out_of_stock') AS out_of_stock_variants
    FROM {{ ref('fct_inventory_levels') }}
    WHERE fulfilment_centre_id IS NOT NULL
    GROUP BY fulfilment_centre_id
),

shipped AS (
    SELECT s.fulfilment_centre_id, COUNT(*) AS parcels_30d, COUNT(DISTINCT s.shop_id) AS shipping_shops_30d
    FROM {{ ref('fct_shipments') }} AS s
    INNER JOIN today AS t ON t.market_code = s.market_code
    WHERE s.fulfilment_centre_id IS NOT NULL AND s.ship_date > DATE_SUB(t.as_of_date, 30)
    GROUP BY s.fulfilment_centre_id
)

SELECT
    f.fulfilment_centre_id,
    f.market_code,
    f.fulfilment_centre_code,
    f.fulfilment_centre_name,
    f.city,
    f.is_active,
    COALESCE(k.shops, 0) AS shops,
    COALESCE(k.variants, 0) AS variants,
    COALESCE(k.units_held, 0) AS units_held,
    COALESCE(k.out_of_stock_variants, 0) AS out_of_stock_variants,
    COALESCE(p.parcels_30d, 0) AS parcels_30d,
    COALESCE(p.shipping_shops_30d, 0) AS shipping_shops_30d
FROM {{ ref('dim_fulfilment_centres') }} AS f
LEFT JOIN stock AS k ON k.fulfilment_centre_id = f.fulfilment_centre_id
LEFT JOIN shipped AS p ON p.fulfilment_centre_id = f.fulfilment_centre_id
ORDER BY f.fulfilment_centre_id
