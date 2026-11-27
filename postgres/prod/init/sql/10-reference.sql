-- Reference data: countries, warehouses, carriers, categories, brands, suppliers.
--
-- Also creates the "seed" schema. It holds the working tables the seed's
-- sessions share, and is dropped again in 99-finish.sql.

CREATE SCHEMA seed;

-- Sizes. Everything scales with SEED_SCALE: 1 is the medium-sized retailer
-- with about a million orders a year.
CREATE UNLOGGED TABLE seed.params AS
SELECT
  s AS scale,
  GREATEST(2000, ROUND(1000000 * s))::INT AS n_orders,
  GREATEST(1000, ROUND(300000 * s))::INT AS n_customers,
  GREATEST(200, ROUND(8000 * s))::INT AS n_products,
  LEAST(400, GREATEST(20, ROUND(400 * s)))::INT AS n_brands,
  LEAST(250, GREATEST(10, ROUND(250 * s)))::INT AS n_suppliers,
  GREATEST(20, ROUND(150 * s))::INT AS n_promotions,
  DATE_TRUNC('day', NOW()) AS today,
  NOW() AS seeded_at
FROM (SELECT :scale::NUMERIC AS s) AS p;

-- weight: share of customers, in percent. warehouse_id: the fulfilment centre
-- that serves the country.
CREATE UNLOGGED TABLE seed.countries (
  country_code TEXT, name TEXT, region TEXT, tax_rate NUMERIC,
  weight INT, warehouse_id INT, dial TEXT, cities TEXT[]
);
INSERT INTO seed.countries VALUES
  ('US', 'United States', 'AMER', 0.0700, 27, 1, '+1', ARRAY['New York', 'Chicago', 'Austin', 'Seattle', 'Denver']),
  ('CA', 'Canada', 'AMER', 0.0500, 5, 1, '+1', ARRAY['Toronto', 'Vancouver', 'Montreal']),
  ('MX', 'Mexico', 'AMER', 0.1600, 2, 1, '+52', ARRAY['Mexico City', 'Guadalajara', 'Monterrey']),
  ('BR', 'Brazil', 'AMER', 0.1700, 2, 1, '+55', ARRAY['Sao Paulo', 'Rio de Janeiro', 'Curitiba']),
  ('GB', 'United Kingdom', 'EMEA', 0.2000, 11, 3, '+44', ARRAY['London', 'Manchester', 'Bristol', 'Leeds']),
  ('IE', 'Ireland', 'EMEA', 0.2300, 1, 3, '+353', ARRAY['Dublin', 'Cork', 'Galway']),
  ('DE', 'Germany', 'EMEA', 0.1900, 9, 2, '+49', ARRAY['Berlin', 'Munich', 'Hamburg', 'Cologne']),
  ('FR', 'France', 'EMEA', 0.2000, 7, 2, '+33', ARRAY['Paris', 'Lyon', 'Marseille']),
  ('NL', 'Netherlands', 'EMEA', 0.2100, 3, 2, '+31', ARRAY['Amsterdam', 'Rotterdam', 'Utrecht']),
  ('ES', 'Spain', 'EMEA', 0.2100, 3, 2, '+34', ARRAY['Madrid', 'Barcelona', 'Valencia']),
  ('IT', 'Italy', 'EMEA', 0.2200, 3, 2, '+39', ARRAY['Milan', 'Rome', 'Turin']),
  ('SE', 'Sweden', 'EMEA', 0.2500, 2, 2, '+46', ARRAY['Stockholm', 'Gothenburg', 'Malmo']),
  ('PL', 'Poland', 'EMEA', 0.2300, 2, 2, '+48', ARRAY['Warsaw', 'Krakow', 'Gdansk']),
  ('CH', 'Switzerland', 'EMEA', 0.0810, 1, 2, '+41', ARRAY['Zurich', 'Geneva', 'Basel']),
  ('AE', 'United Arab Emirates', 'EMEA', 0.0500, 1, 2, '+971', ARRAY['Dubai', 'Abu Dhabi', 'Sharjah']),
  ('ZA', 'South Africa', 'EMEA', 0.1500, 1, 2, '+27', ARRAY['Cape Town', 'Johannesburg', 'Durban']),
  ('VN', 'Vietnam', 'APAC', 0.1000, 4, 4, '+84', ARRAY['Ho Chi Minh City', 'Hanoi', 'Da Nang']),
  ('SG', 'Singapore', 'APAC', 0.0900, 2, 4, '+65', ARRAY['Singapore']),
  ('JP', 'Japan', 'APAC', 0.1000, 4, 4, '+81', ARRAY['Tokyo', 'Osaka', 'Fukuoka']),
  ('AU', 'Australia', 'APAC', 0.1000, 3, 4, '+61', ARRAY['Sydney', 'Melbourne', 'Brisbane']),
  ('KR', 'South Korea', 'APAC', 0.1000, 2, 4, '+82', ARRAY['Seoul', 'Busan', 'Incheon']),
  ('IN', 'India', 'APAC', 0.1800, 2, 4, '+91', ARRAY['Mumbai', 'Bengaluru', 'Delhi']),
  ('TH', 'Thailand', 'APAC', 0.0700, 1, 4, '+66', ARRAY['Bangkok', 'Chiang Mai', 'Phuket']),
  ('MY', 'Malaysia', 'APAC', 0.0800, 1, 4, '+60', ARRAY['Kuala Lumpur', 'Penang', 'Johor Bahru']),
  ('NZ', 'New Zealand', 'APAC', 0.1500, 1, 4, '+64', ARRAY['Auckland', 'Wellington', 'Christchurch']);

INSERT INTO countries (country_code, name, region, tax_rate)
SELECT country_code, name, region, tax_rate FROM seed.countries ORDER BY country_code;

-- One array element per percent of weight, so that slots[1 + floor(random() * 100)]
-- draws a country with the right probability.
CREATE UNLOGGED TABLE seed.picks AS
SELECT ARRAY_AGG(country_code ORDER BY country_code) AS country_slots
FROM seed.countries CROSS JOIN LATERAL GENERATE_SERIES(1, weight);

INSERT INTO warehouses (warehouse_id, code, name, city, country_code) VALUES
  (1, 'WH-AMER', 'Columbus fulfilment centre', 'Columbus', 'US'),
  (2, 'WH-EU', 'Rotterdam fulfilment centre', 'Rotterdam', 'NL'),
  (3, 'WH-UK', 'Birmingham fulfilment centre', 'Birmingham', 'GB'),
  (4, 'WH-APAC', 'Singapore fulfilment centre', 'Singapore', 'SG');

-- Carriers 1 to 6 each serve one region; 7 and 8 deliver everywhere.
INSERT INTO carriers (carrier_id, name, service_level, delivery_days) VALUES
  (1, 'Kestrel Parcel', 'standard', 4),
  (2, 'Great Lakes Courier', 'standard', 5),
  (3, 'EuroDash', 'standard', 4),
  (4, 'Albion Post', 'standard', 3),
  (5, 'Pacific Rim Logistics', 'standard', 5),
  (6, 'Lion City Couriers', 'standard', 4),
  (7, 'SwiftWing Express', 'express', 2),
  (8, 'SlowBoat Economy', 'economy', 8);

-- Twelve departments of twelve categories each. An item is
-- 'category name:noun used in product names'. price_mid is the typical list
-- price in the department, cost_ratio the typical cost as a share of price.
CREATE UNLOGGED TABLE seed.departments (dept_no INT, name TEXT, price_mid NUMERIC, cost_ratio NUMERIC, items TEXT[]);
INSERT INTO seed.departments VALUES
  (1, 'Electronics', 95, 0.72, ARRAY['Headphones:Headphones', 'Smartphones:Smartphone', 'Laptops:Laptop', 'Tablets:Tablet',
      'Cameras:Camera', 'Smartwatches:Smartwatch', 'Speakers:Speaker', 'Monitors:Monitor', 'Keyboards:Keyboard',
      'Chargers:Charger', 'Routers:Router', 'Televisions:Television']),
  (2, 'Home and Kitchen', 34, 0.55, ARRAY['Blenders:Blender', 'Coffee Makers:Coffee Maker', 'Cookware:Cookware Set',
      'Knife Sets:Knife Set', 'Vacuum Cleaners:Vacuum Cleaner', 'Air Fryers:Air Fryer', 'Bedding:Bedding Set', 'Lamps:Lamp',
      'Storage Boxes:Storage Box', 'Dinnerware:Dinnerware Set', 'Toasters:Toaster', 'Kettles:Kettle']),
  (3, 'Fashion', 30, 0.42, ARRAY['T-Shirts:T-Shirt', 'Jeans:Jeans', 'Jackets:Jacket', 'Dresses:Dress', 'Sneakers:Sneakers',
      'Boots:Boots', 'Sweaters:Sweater', 'Backpacks:Backpack', 'Hats:Hat', 'Scarves:Scarf', 'Belts:Belt',
      'Sunglasses:Sunglasses']),
  (4, 'Beauty', 17, 0.38, ARRAY['Moisturisers:Moisturiser', 'Shampoos:Shampoo', 'Perfumes:Perfume', 'Lipsticks:Lipstick',
      'Face Masks:Face Mask', 'Sunscreens:Sunscreen', 'Hair Dryers:Hair Dryer', 'Serums:Serum', 'Nail Polishes:Nail Polish',
      'Razors:Razor', 'Body Lotions:Body Lotion', 'Cleansers:Cleanser']),
  (5, 'Sports and Outdoors', 38, 0.55, ARRAY['Yoga Mats:Yoga Mat', 'Dumbbells:Dumbbell Set', 'Running Shoes:Running Shoes',
      'Tents:Tent', 'Sleeping Bags:Sleeping Bag', 'Bicycles:Bicycle', 'Helmets:Helmet', 'Water Bottles:Water Bottle',
      'Fitness Trackers:Fitness Tracker', 'Hiking Poles:Hiking Poles', 'Footballs:Football', 'Tennis Rackets:Tennis Racket']),
  (6, 'Books', 13, 0.60, ARRAY['Novels:Novel', 'Cookbooks:Cookbook', 'Biographies:Biography', 'Children''s Books:Picture Book',
      'Travel Guides:Travel Guide', 'Textbooks:Textbook', 'Comics:Comic Collection', 'Notebooks:Notebook', 'Art Books:Art Book',
      'Science Books:Science Book', 'History Books:History Book', 'Poetry Collections:Poetry Collection']),
  (7, 'Toys and Games', 20, 0.50, ARRAY['Board Games:Board Game', 'Puzzles:Puzzle', 'Building Sets:Building Set', 'Dolls:Doll',
      'Remote Control Cars:Remote Control Car', 'Plush Toys:Plush Toy', 'Card Games:Card Game',
      'Educational Toys:Learning Kit', 'Action Figures:Action Figure', 'Kites:Kite', 'Play Tents:Play Tent',
      'Model Kits:Model Kit']),
  (8, 'Grocery', 9, 0.68, ARRAY['Coffee Beans:Coffee Beans', 'Teas:Tea', 'Olive Oils:Olive Oil', 'Chocolates:Chocolate Box',
      'Pasta:Pasta', 'Spices:Spice Mix', 'Snack Bars:Snack Bars', 'Honey:Honey', 'Breakfast Cereals:Cereal',
      'Nut Butters:Nut Butter', 'Sauces:Sauce', 'Dried Fruit:Dried Fruit']),
  (9, 'Garden and DIY', 32, 0.58, ARRAY['Drills:Drill', 'Garden Hoses:Garden Hose', 'Planters:Planter', 'Lawn Mowers:Lawn Mower',
      'Tool Sets:Tool Set', 'Paint Brushes:Paint Brush Set', 'Ladders:Ladder', 'Outdoor Lights:Outdoor Light',
      'Seeds:Seed Pack', 'Wheelbarrows:Wheelbarrow', 'Work Gloves:Work Gloves', 'Barbecues:Barbecue']),
  (10, 'Pets', 18, 0.60, ARRAY['Dog Food:Dog Food', 'Cat Food:Cat Food', 'Pet Beds:Pet Bed', 'Leashes:Leash',
      'Scratching Posts:Scratching Post', 'Aquariums:Aquarium', 'Pet Toys:Pet Toy', 'Litter Boxes:Litter Box',
      'Bird Feeders:Bird Feeder', 'Pet Carriers:Pet Carrier', 'Grooming Kits:Grooming Kit', 'Pet Bowls:Pet Bowl']),
  (11, 'Office', 38, 0.60, ARRAY['Desk Chairs:Desk Chair', 'Standing Desks:Standing Desk', 'Printers:Printer', 'Pens:Pen Set',
      'Planners:Planner', 'Desk Lamps:Desk Lamp', 'Filing Cabinets:Filing Cabinet', 'Whiteboards:Whiteboard',
      'Staplers:Stapler', 'Paper Shredders:Paper Shredder', 'Monitor Stands:Monitor Stand', 'Envelopes:Envelope Pack']),
  (12, 'Baby', 34, 0.58, ARRAY['Strollers:Stroller', 'Car Seats:Car Seat', 'Baby Monitors:Baby Monitor', 'Diapers:Diaper Pack',
      'Baby Bottles:Baby Bottle', 'Cribs:Crib', 'High Chairs:High Chair', 'Baby Carriers:Baby Carrier',
      'Pacifiers:Pacifier Set', 'Changing Mats:Changing Mat', 'Baby Blankets:Baby Blanket', 'Teethers:Teether']);

-- Departments get ids 1 to 12, their categories 13 to 156.
CREATE UNLOGGED TABLE seed.leaf_categories AS
SELECT 12 + (d.dept_no - 1) * 12 + i.ord::INT AS category_id, d.dept_no,
       SPLIT_PART(i.item, ':', 1) AS name, SPLIT_PART(i.item, ':', 2) AS noun,
       d.price_mid, d.cost_ratio
FROM seed.departments AS d CROSS JOIN LATERAL UNNEST(d.items) WITH ORDINALITY AS i(item, ord);

INSERT INTO categories (category_id, parent_category_id, name)
SELECT dept_no, NULL, name FROM seed.departments ORDER BY dept_no;
INSERT INTO categories (category_id, parent_category_id, name)
SELECT category_id, dept_no, name FROM seed.leaf_categories ORDER BY category_id;

-- Invented names: twenty beginnings times twenty endings.
INSERT INTO brands (brand_id, name)
SELECT n,
       (ARRAY['Nor', 'Vel', 'Kav', 'Lum', 'Ard', 'Zen', 'Tor', 'Mir', 'Sol', 'Bex',
              'Cal', 'Drav', 'Elm', 'Fen', 'Gal', 'Hal', 'Jun', 'Kor', 'Lys', 'Orn'])[1 + (n - 1) % 20]
    || (ARRAY['ora', 'ix', 'ent', 'ico', 'ara', 'um', 'eo', 'yn', 'is', 'ex',
              'ova', 'ane', 'io', 'ux', 'ern', 'ada', 'ith', 'on', 'ely', 'ar'])[1 + ((n - 1) / 20) % 20]
FROM seed.params AS p, GENERATE_SERIES(1, p.n_brands) AS n;

INSERT INTO suppliers (supplier_id, name, contact_email, country_code, lead_time_days, payment_terms_days, is_active, created_at, updated_at)
SELECT n,
       first_word || ' ' || second_word || ' Ltd',
       'orders@' || LOWER(REPLACE(first_word, ' ', '')) || '-' || LOWER(second_word) || '.example.com',
       country_code,
       CASE WHEN country_code IN ('US', 'DE', 'GB', 'NL', 'FR') THEN 5 + FLOOR(u1 * 10)::INT ELSE 12 + FLOOR(u1 * 24)::INT END,
       (ARRAY[15, 30, 30, 45, 60])[1 + FLOOR(u2 * 5)::INT],
       u3 > 0.04,
       created_at, created_at
FROM (
  SELECT n,
         (ARRAY['Harbor', 'Summit', 'Pioneer', 'Atlas', 'Evergreen', 'Blue Ridge', 'Ironwood', 'Golden Gate', 'Redwood',
                'Silverline', 'Crescent', 'Liberty', 'Meridian', 'Cascade', 'Pinnacle', 'Horizon', 'Keystone', 'Lakeshore',
                'Monarch', 'Oakfield', 'Riverbend', 'Stonebridge', 'Trident', 'Westgate', 'Brightwater'])[1 + (n - 1) % 25] AS first_word,
         (ARRAY['Trading', 'Supply', 'Wholesale', 'Distribution', 'Imports', 'Manufacturing', 'Goods', 'Sourcing',
                'Partners', 'Industries'])[1 + ((n - 1) / 25) % 10] AS second_word,
         k.country_slots[1 + FLOOR(RANDOM() * 100)::INT] AS country_code,
         RANDOM() AS u1, RANDOM() AS u2, RANDOM() AS u3,
         p.today - INTERVAL '365 days' - RANDOM() * INTERVAL '1500 days' AS created_at
  FROM seed.params AS p, seed.picks AS k, GENERATE_SERIES(1, p.n_suppliers) AS n
) AS s
ORDER BY n;
