SELECT
    price_change_id,
    product_id,
    old_price,
    new_price,
    new_price - old_price AS change_amount,
    ROUND((new_price - old_price) / NULLIF(old_price, 0), 4) AS change_rate,
    changed_at,
    CAST(changed_at AS DATE) AS change_date
FROM {{ ref('stg_shop__product_price_history') }}
