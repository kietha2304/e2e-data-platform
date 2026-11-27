-- orders and order_items.

INSERT INTO orders (order_id, customer_id, shipping_address_id, promotion_id, channel, status, currency,
                    subtotal_amount, discount_amount, shipping_amount, tax_amount, total_amount,
                    ordered_at, created_at, updated_at)
SELECT o.order_id, o.customer_id, o.shipping_address_id, m.promotion_id, o.channel, o.status, 'USD',
       m.subtotal, m.discount, m.shipping, m.tax, m.total,
       o.ordered_at, o.ordered_at,
       GREATEST(o.ordered_at, o.paid_at, o.shipped_at, o.delivered_at, o.cancelled_at)
FROM seed.orders AS o
JOIN seed.order_money AS m USING (order_id)
ORDER BY o.order_id;

INSERT INTO order_items (order_item_id, order_id, product_id, quantity, unit_price, discount_amount, created_at, updated_at)
SELECT order_item_id, order_id, product_id, quantity, unit_price, discount_amount, ordered_at, ordered_at
FROM seed.items
ORDER BY order_item_id;
