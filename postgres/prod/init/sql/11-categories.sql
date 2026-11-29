-- Reference data: the category tree, brands and commission rates.

-- The sixteen top-level categories. share: percent of listings. price_usd and
-- spread: the middle and the width of the price range, in US dollars. grams: a
-- typical parcel. commission: what a standard shop pays, in percent. options:
-- what the variants of a product differ in. An entry of tree is
-- 'level 2 name:level 3 name|level 3 name|...'.
CREATE UNLOGGED TABLE seed.l1 (l1_id INT, name TEXT, share INT, price_usd FLOAT8, spread FLOAT8, grams INT, commission NUMERIC, options TEXT, tree TEXT[]);
INSERT INTO seed.l1 VALUES
  (1, 'Women''s Fashion', 12, 4.1, 0.55, 300, 8.0, 'apparel', ARRAY[
    'Dresses:Casual Dresses|Maxi Dresses|Party Dresses|Shirt Dresses', 'Tops:T-Shirts|Blouses|Tank Tops|Crop Tops',
    'Bottoms:Jeans|Skirts|Shorts|Leggings|Culottes', 'Outerwear:Jackets|Cardigans|Blazers',
    'Muslim Wear:Hijabs|Abayas|Tunics|Prayer Sets', 'Lingerie and Sleepwear:Bras|Pyjamas|Shapewear',
    'Traditional Wear:Ao Dai|Kebaya|Batik Blouses']),
  (2, 'Men''s Fashion', 7, 4.7, 0.55, 350, 8.0, 'apparel', ARRAY[
    'Tops:T-Shirts|Polo Shirts|Casual Shirts|Formal Shirts', 'Bottoms:Jeans|Chinos|Shorts|Joggers',
    'Outerwear:Jackets|Hoodies|Windbreakers', 'Underwear and Socks:Boxers|Briefs|Socks',
    'Muslim Wear:Koko Shirts|Sarongs|Kopiah', 'Traditional Wear:Batik Shirts|Barong Shirts', 'Sleepwear:Pyjama Sets|Sleep Shorts']),
  (3, 'Mobile and Gadgets', 9, 5.0, 1.10, 250, 4.0, 'device', ARRAY[
    'Mobile Phones:Android Phones|iPhones|Feature Phones', 'Phone Cases:Silicone Cases|Clear Cases|Leather Flip Cases|Rugged Cases',
    'Chargers and Cables:Charging Cables|Wall Chargers|Wireless Chargers|Car Chargers', 'Power Banks:Slim Power Banks|Fast Charging Power Banks|Magnetic Power Banks',
    'Wearables:Smartwatches|Fitness Bands|Watch Straps', 'Tablets:Android Tablets|iPads|Tablet Cases',
    'Screen Protectors:Tempered Glass|Privacy Films|Camera Lens Protectors']),
  (4, 'Consumer Electronics', 5, 9.9, 0.95, 600, 4.5, 'colour', ARRAY[
    'Audio:Wireless Earbuds|Headphones|Bluetooth Speakers|Microphones', 'TV and Video:Smart TVs|TV Boxes|Projectors',
    'Cameras:Action Cameras|Mirrorless Cameras|Security Cameras|Tripods', 'Gaming:Game Controllers|Gaming Headsets|Console Games',
    'Smart Home:Smart Plugs|Smart Bulbs|Video Doorbells', 'Batteries:AA Batteries|Rechargeable Batteries|Battery Chargers']),
  (5, 'Computers and Accessories', 4, 8.8, 1.00, 500, 4.0, 'colour', ARRAY[
    'Laptops:Ultrabooks|Gaming Laptops|Student Laptops', 'Peripherals:Keyboards|Mice|Webcams|Mouse Pads',
    'Storage:USB Flash Drives|External Hard Drives|Memory Cards|SSDs', 'Networking:WiFi Routers|WiFi Extenders|Network Cables',
    'Components:Monitors|RAM Modules|Graphics Cards', 'Printers and Ink:Printers|Ink Cartridges|Label Printers',
    'Laptop Accessories:Laptop Sleeves|Laptop Stands|USB Hubs']),
  (6, 'Home and Living', 11, 3.6, 0.75, 900, 7.0, 'size', ARRAY[
    'Bedding:Bed Sheets|Pillows|Blankets|Mattress Toppers', 'Kitchen and Dining:Cookware|Food Containers|Tumblers|Knives|Dinnerware',
    'Home Decor:Wall Art|Artificial Plants|Fairy Lights|Curtains', 'Storage and Organisation:Storage Boxes|Shoe Racks|Hangers|Drawer Organisers',
    'Furniture:Office Chairs|Study Desks|Shelves|Wardrobes', 'Bathroom:Towels|Shower Heads|Bath Mats',
    'Cleaning and Laundry:Mops|Laundry Baskets|Cleaning Cloths', 'Lighting:LED Bulbs|Desk Lamps|Ceiling Lights']),
  (7, 'Home Appliances', 4, 13.2, 0.80, 2500, 4.5, 'colour', ARRAY[
    'Kitchen Appliances:Rice Cookers|Air Fryers|Blenders|Electric Kettles|Microwave Ovens', 'Cooling and Air Care:Stand Fans|Air Purifiers|Air Conditioners|Humidifiers',
    'Garment Care:Steam Irons|Garment Steamers|Washing Machines', 'Vacuums and Floor Care:Vacuum Cleaners|Robot Vacuums|Handheld Vacuums',
    'Personal Care Appliances:Hair Dryers|Hair Straighteners|Electric Shavers', 'Water Appliances:Water Dispensers|Water Purifiers|Water Heaters']),
  (8, 'Beauty and Personal Care', 12, 3.3, 0.65, 200, 7.5, 'shade', ARRAY[
    'Skincare:Facial Cleansers|Serums|Moisturisers|Sunscreens|Sheet Masks|Toners', 'Makeup:Lipsticks|Cushion Foundations|Mascaras|Eyeshadow Palettes|Lip Tints',
    'Hair Care:Shampoos|Conditioners|Hair Oils|Hair Dyes', 'Fragrance:Perfumes|Body Mists|Perfume Gift Sets',
    'Bath and Body:Body Wash|Body Lotions|Deodorants|Hand Creams', 'Men''s Grooming:Razors|Beard Trimmers|Face Wash',
    'Beauty Tools:Makeup Brushes|Facial Rollers|Nail Kits']),
  (9, 'Health', 5, 4.4, 0.60, 250, 6.5, 'pack', ARRAY[
    'Supplements:Vitamin C|Multivitamins|Collagen|Fish Oil|Protein Powder', 'Medical Supplies:Face Masks|Thermometers|Blood Pressure Monitors|Plasters',
    'Personal Hygiene:Hand Sanitisers|Sanitary Pads|Toothpaste|Toothbrushes', 'Traditional Remedies:Herbal Teas|Medicated Oils|Balms',
    'Vision Care:Contact Lens Solution|Eye Drops|Eye Masks', 'Massage and Relaxation:Massage Guns|Foot Massagers|Heating Pads']),
  (10, 'Mom and Baby', 6, 5.0, 0.70, 600, 6.0, 'pack', ARRAY[
    'Diapering:Diapers|Baby Wipes|Changing Mats', 'Feeding:Baby Bottles|Breast Pumps|Formula Milk|Bibs|Sippy Cups',
    'Baby Gear:Strollers|Car Seats|Baby Carriers', 'Baby Clothing:Rompers|Baby Socks|Baby Hats|Swaddles',
    'Toys and Learning:Rattles|Play Mats|Flash Cards', 'Maternity:Maternity Dresses|Nursing Bras|Belly Bands',
    'Baby Care:Baby Shampoo|Baby Lotion|Nail Clippers']),
  (11, 'Food and Beverages', 6, 1.9, 0.55, 500, 5.5, 'pack', ARRAY[
    'Snacks:Chips|Biscuits|Nuts|Dried Fruit|Seaweed Snacks', 'Beverages:Instant Coffee|Tea|Milk Tea Kits|Energy Drinks',
    'Cooking Essentials:Instant Noodles|Rice|Cooking Oil|Sauces|Spices', 'Confectionery:Chocolates|Candies|Gummies',
    'Breakfast:Cereals|Oats|Spreads', 'Local Specialities:Sambal|Fish Sauce|Dried Mango|Kaya', 'Baking:Flour|Baking Chocolate|Sprinkles']),
  (12, 'Sports and Outdoors', 4, 5.2, 0.75, 700, 6.5, 'size', ARRAY[
    'Sportswear:Sports Bras|Running Shorts|Jerseys|Compression Tights', 'Fitness Equipment:Dumbbells|Yoga Mats|Resistance Bands|Jump Ropes',
    'Outdoor and Camping:Tents|Sleeping Bags|Camping Stoves|Headlamps', 'Cycling:Bicycles|Bike Helmets|Bike Lights',
    'Racket Sports:Badminton Rackets|Shuttlecocks|Pickleball Paddles', 'Team Sports:Footballs|Basketballs|Football Boots',
    'Water Sports:Swimsuits|Swimming Goggles|Swim Caps']),
  (13, 'Shoes and Bags', 6, 6.1, 0.60, 700, 8.0, 'shoes', ARRAY[
    'Women''s Shoes:Sandals|Flats|Heels|Sneakers', 'Men''s Shoes:Sneakers|Loafers|Sandals|Formal Shoes',
    'Women''s Bags:Handbags|Tote Bags|Sling Bags|Purses', 'Men''s Bags:Backpacks|Messenger Bags|Wallets',
    'Luggage:Suitcases|Travel Bags|Luggage Covers', 'Kids'' Shoes:School Shoes|Kids'' Sandals|Kids'' Sneakers',
    'Shoe Care:Insoles|Shoe Cleaners|Shoelaces']),
  (14, 'Watches and Accessories', 3, 3.9, 0.85, 150, 8.5, 'colour', ARRAY[
    'Watches:Men''s Watches|Women''s Watches|Couple Watches', 'Jewellery:Necklaces|Earrings|Bracelets|Rings',
    'Eyewear:Sunglasses|Blue Light Glasses|Reading Glasses', 'Hair Accessories:Hair Clips|Scrunchies|Headbands',
    'Belts and Hats:Belts|Caps|Bucket Hats', 'Scarves and Gloves:Scarves|Bandanas|Sun Sleeves']),
  (15, 'Automotive and Motorcycles', 3, 4.4, 0.80, 800, 6.0, 'size', ARRAY[
    'Motorcycle Accessories:Motorcycle Helmets|Phone Holders|Raincoats|Riding Gloves', 'Motorcycle Parts:Brake Pads|Motor Oil|Spark Plugs|Side Mirrors',
    'Car Accessories:Seat Covers|Dash Cams|Car Air Fresheners|Phone Mounts', 'Car Care:Car Wax|Microfibre Cloths|Tyre Inflators',
    'Car Electronics:Car Chargers|Reverse Cameras|Car Vacuums', 'Tools:Screwdriver Sets|Socket Sets|Jump Starters']),
  (16, 'Hobbies, Books and Stationery', 3, 2.8, 0.70, 400, 6.5, 'pack', ARRAY[
    'Books:Novels|Self-Help Books|Comics and Manga|Children''s Books|Textbooks', 'Stationery:Notebooks|Gel Pens|Sticky Notes|Planners',
    'Toys and Games:Building Blocks|Board Games|Plush Toys|Puzzles|Remote Control Cars', 'Collectibles:Photocards|Figurines|Trading Cards',
    'Arts and Crafts:Paint Sets|Crochet Kits|Stickers', 'Pet Supplies:Cat Food|Dog Food|Cat Litter|Pet Toys',
    'Musical Instruments:Ukuleles|Guitar Strings|Kalimbas']);

-- The tree with ids: level 1 gets 1 to 16, then level 2, then level 3.
CREATE UNLOGGED TABLE seed.categories AS
WITH l2 AS (
  SELECT c.l1_id, t.ord, SPLIT_PART(t.entry, ':', 1) AS name, SPLIT_PART(t.entry, ':', 2) AS leaves,
         16 + ROW_NUMBER() OVER (ORDER BY c.l1_id, t.ord) AS category_id
  FROM seed.l1 AS c CROSS JOIN LATERAL UNNEST(c.tree) WITH ORDINALITY AS t(entry, ord)
), l3 AS (
  SELECT l2.l1_id, l2.category_id AS parent_category_id, x.name,
         16 + (SELECT COUNT(*) FROM l2) + ROW_NUMBER() OVER (ORDER BY l2.category_id, x.ord) AS category_id
  FROM l2 CROSS JOIN LATERAL UNNEST(STRING_TO_ARRAY(l2.leaves, '|')) WITH ORDINALITY AS x(name, ord)
)
SELECT l1_id::BIGINT AS category_id, NULL::BIGINT AS parent_category_id, 1 AS level, name, l1_id FROM seed.l1
UNION ALL SELECT category_id, l1_id, 2, name, l1_id FROM l2
UNION ALL SELECT category_id, parent_category_id, 3, name, l1_id FROM l3;

INSERT INTO categories (category_id, parent_category_id, level, name)
SELECT category_id, parent_category_id, level, name FROM seed.categories ORDER BY category_id;

-- The level 3 categories of each level 1, for drawing a product's category.
ALTER TABLE seed.l1 ADD COLUMN leaf_ids BIGINT[], ADD COLUMN leaf_names TEXT[];
UPDATE seed.l1 AS c SET (leaf_ids, leaf_names) =
  (SELECT ARRAY_AGG(k.category_id ORDER BY k.category_id), ARRAY_AGG(k.name ORDER BY k.category_id)
   FROM seed.categories AS k WHERE k.level = 3 AND k.l1_id = c.l1_id);

-- One row per percent of listings, for drawing a shop's main category.
CREATE UNLOGGED TABLE seed.l1_slots AS
SELECT (ROW_NUMBER() OVER (ORDER BY l1_id, g) - 1)::INT AS slot, l1_id FROM seed.l1 CROSS JOIN LATERAL GENERATE_SERIES(1, share) AS g;

-- What buyers type into the search box: the names of the level 2 and level 3
-- categories, some searched far more than others, and each market with its
-- own favourites. rank_no is the term's usual place in the market: the first
-- 45 are in the daily list of most searched terms on practically every day
-- (35-traffic.sql), and those are what sellers bid on (22-ads.sql).
CREATE UNLOGGED TABLE seed.market_terms AS
SELECT m.market_code, t.term_no, t.keyword, x.popularity / SUM(x.popularity) OVER (PARTITION BY m.market_code) AS share_of_searches,
       ROW_NUMBER() OVER (PARTITION BY m.market_code ORDER BY x.popularity DESC) AS rank_no
FROM (
  SELECT ROW_NUMBER() OVER (ORDER BY k.keyword) AS term_no, k.keyword, EXP(RANDOM_NORMAL(0, 1.1)) AS weight
  FROM (SELECT DISTINCT LOWER(name) AS keyword FROM seed.categories WHERE level > 1) AS k
) AS t
CROSS JOIN seed.markets AS m
CROSS JOIN LATERAL (SELECT t.weight * (0.5 + seed.h(t.term_no, ASCII(m.market_code) * 7 + ASCII(RIGHT(m.market_code, 1)))) AS popularity) AS x;

-- The much-searched terms of each top-level category in each market, best first.
CREATE UNLOGGED TABLE seed.category_terms AS
SELECT t.market_code, c.l1_id, ARRAY_AGG(t.keyword ORDER BY t.rank_no) AS head_terms
FROM seed.market_terms AS t JOIN (SELECT DISTINCT LOWER(name) AS keyword, l1_id FROM seed.categories WHERE level > 1) AS c USING (keyword)
WHERE t.rank_no <= 45
GROUP BY t.market_code, c.l1_id;

-- 1,200 invented brand names: forty beginnings times thirty endings. A brand
-- belongs to one top-level category: 1 + (brand_id - 1) modulo 16. One brand
-- in eight has an official store in the mall.
INSERT INTO brands (brand_id, name, is_authorised, is_active)
SELECT n,
       (ARRAY['Nor', 'Vel', 'Kav', 'Lum', 'Ard', 'Zen', 'Tor', 'Mir', 'Sol', 'Bex', 'Cal', 'Drav', 'Elm', 'Fen', 'Gal', 'Hal', 'Jun', 'Kor', 'Lys', 'Orn',
              'Pax', 'Quil', 'Riv', 'Sen', 'Tal', 'Ul', 'Vin', 'Wex', 'Xan', 'Yor', 'Zul', 'Ast', 'Bri', 'Cor', 'Dex', 'Evo', 'Flo', 'Gem', 'Hex', 'Iva'])[1 + (n - 1) % 40]
    || (ARRAY['ora', 'ix', 'ent', 'ico', 'ara', 'um', 'eo', 'yn', 'is', 'ex', 'ova', 'ane', 'io', 'ux', 'ern',
              'ada', 'ith', 'on', 'ely', 'ar', 'ina', 'ose', 'ique', 'ello', 'aro', 'esta', 'iva', 'onix', 'ura', 'elle'])[1 + ((n - 1) / 40) % 30],
       ((n - 1) / 16) % 8 = 3, n % 97 <> 0
FROM GENERATE_SERIES(1, 1200) AS n;

-- Commission by market, top-level category and kind of shop. Mall shops pay
-- the most. Every market raised its rates once during the seeded year, each
-- on its own date, so there is an earlier rate that has ended.
CREATE UNLOGGED TABLE seed.commission AS
SELECT ROW_NUMBER() OVER (ORDER BY r.is_current, m.market_code, c.l1_id, t.ord) AS commission_rate_id,
       m.market_code, c.l1_id, t.shop_type,
       ((c.commission + t.extra + m.extra - CASE WHEN r.is_current THEN 0 ELSE 0.75 END) / 100)::NUMERIC(6, 4) AS rate,
       CASE WHEN r.is_current THEN m.changed_on ELSE m.launched_on END AS effective_from,
       CASE WHEN r.is_current THEN NULL ELSE m.changed_on - 1 END AS effective_to
FROM (
  SELECT k.market_code, k.launched_on, x.extra,
         ((p.seeded_at AT TIME ZONE k.timezone)::DATE - x.days_ago) AS changed_on
  FROM seed.markets AS k CROSS JOIN seed.params AS p
  JOIN (VALUES ('ID', 0.5, 95), ('VN', 0.0, 150), ('TH', 0.5, 210), ('PH', -0.5, 60), ('MY', 0.0, 270), ('SG', -1.0, 120)) AS x(market_code, extra, days_ago) USING (market_code)
) AS m
CROSS JOIN seed.l1 AS c
CROSS JOIN (VALUES (1, 'standard', 0.0), (2, 'preferred', 0.5), (3, 'mall', 4.0)) AS t(ord, shop_type, extra)
CROSS JOIN (VALUES (FALSE), (TRUE)) AS r(is_current);

INSERT INTO commission_rates (commission_rate_id, market_code, category_id, shop_type, rate, effective_from, effective_to)
SELECT commission_rate_id, market_code, l1_id, shop_type, rate, effective_from, effective_to FROM seed.commission ORDER BY commission_rate_id;

ANALYZE seed.l1, seed.categories, seed.l1_slots, seed.commission, seed.market_terms, seed.category_terms;
