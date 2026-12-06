-- =====================================================================
-- ETL: Sakila (OLTP, schema `sakila`) -> sakila_dw
-- Run after 01_create_dw_schema.sql. Both schemas on same MySQL server.
-- Loading order: date -> location -> customer/staff/store -> film, actor, bridge -> facts
-- =====================================================================
USE sakila_dw;

-- ---- 1. dim_date (generated, not extracted) ----
SET SESSION cte_max_recursion_depth = 20000;
INSERT IGNORE INTO dim_date
WITH RECURSIVE d AS (
  SELECT DATE('2005-01-01') AS dt
  UNION ALL SELECT dt + INTERVAL 1 DAY FROM d WHERE dt < '2030-12-31'
)
SELECT YEAR(dt)*10000+MONTH(dt)*100+DAY(dt), dt, DAY(dt), DAYNAME(dt), DAYOFWEEK(dt),
       WEEKOFYEAR(dt), MONTH(dt), MONTHNAME(dt), QUARTER(dt), YEAR(dt),
       DAYOFWEEK(dt) IN (1,7)
FROM d;

-- ---- 2. dim_location (address + city + country) ----
INSERT INTO dim_location (address_id, address, district, postal_code, city, country)
SELECT a.address_id, TRIM(a.address), TRIM(a.district), NULLIF(TRIM(a.postal_code),''),
       TRIM(ci.city), TRIM(co.country)
FROM sakila.address a
JOIN sakila.city    ci ON ci.city_id    = a.city_id
JOIN sakila.country co ON co.country_id = ci.country_id
ON DUPLICATE KEY UPDATE address=VALUES(address), district=VALUES(district),
  postal_code=VALUES(postal_code), city=VALUES(city), country=VALUES(country);

-- ---- 3a. dim_customer (SCD2) ----
-- Step 1: close current rows whose tracked attributes changed
UPDATE dim_customer d
JOIN sakila.customer c  ON c.customer_id = d.customer_id AND d.is_current = 1
JOIN dim_location l     ON l.address_id  = c.address_id
SET d.effective_to = CURDATE() - INTERVAL 1 DAY, d.is_current = 0
WHERE d.location_key <> l.location_key OR d.is_active <> c.active
   OR d.full_name <> CONCAT(c.first_name,' ',c.last_name) OR NOT (d.email <=> c.email);
-- Step 2: insert new customers and new versions of changed customers
INSERT INTO dim_customer (customer_id, full_name, email, is_active, create_date, location_key, effective_from)
SELECT c.customer_id,
       CONCAT(UPPER(LEFT(c.first_name,1)), LOWER(SUBSTRING(c.first_name,2)), ' ',
              UPPER(LEFT(c.last_name,1)),  LOWER(SUBSTRING(c.last_name,2))),
       LOWER(TRIM(c.email)), c.active, DATE(c.create_date), l.location_key,
       CASE WHEN EXISTS (SELECT 1 FROM dim_customer o WHERE o.customer_id=c.customer_id)
            THEN CURDATE() ELSE '1900-01-01' END       -- first load: valid since the beginning
FROM sakila.customer c
JOIN dim_location l ON l.address_id = c.address_id
LEFT JOIN dim_customer d ON d.customer_id = c.customer_id AND d.is_current = 1
WHERE d.customer_key IS NULL;      -- no current row => new customer or just-expired version

-- ---- 3b. dim_staff (SCD2) ----
UPDATE dim_staff d
JOIN sakila.staff s ON s.staff_id = d.staff_id AND d.is_current = 1
SET d.effective_to = CURDATE() - INTERVAL 1 DAY, d.is_current = 0
WHERE d.is_active <> s.active OR d.full_name <> CONCAT(s.first_name,' ',s.last_name)
   OR NOT (d.email <=> s.email);
INSERT INTO dim_staff (staff_id, full_name, email, is_active, effective_from)
SELECT s.staff_id, CONCAT(s.first_name,' ',s.last_name), LOWER(TRIM(s.email)), s.active,
       CASE WHEN EXISTS (SELECT 1 FROM dim_staff o WHERE o.staff_id=s.staff_id) THEN CURDATE() ELSE '1900-01-01' END
FROM sakila.staff s
LEFT JOIN dim_staff d ON d.staff_id = s.staff_id AND d.is_current = 1
WHERE d.staff_key IS NULL;

-- ---- 3c. dim_store ----
INSERT INTO dim_store (store_id, manager_name, location_key)
SELECT st.store_id, CONCAT(m.first_name,' ',m.last_name), l.location_key
FROM sakila.store st
JOIN sakila.staff m   ON m.staff_id   = st.manager_staff_id
JOIN dim_location l   ON l.address_id = st.address_id
ON DUPLICATE KEY UPDATE manager_name=VALUES(manager_name), location_key=VALUES(location_key);

-- ---- 4a. dim_film (SCD1: overwrite) ----
INSERT INTO dim_film (film_id, title, description, release_year, category_name, language_name,
                      original_language, rating, length_minutes, length_band,
                      rental_duration_days, rental_rate, replacement_cost, special_features)
SELECT f.film_id, f.title, f.description, f.release_year,
       COALESCE(cat.name,'Unknown'), lang.name, olang.name, f.rating, f.length,
       CASE WHEN f.length IS NULL THEN 'Unknown' WHEN f.length < 90 THEN 'Short'
            WHEN f.length <= 120 THEN 'Medium' ELSE 'Long' END,
       f.rental_duration, f.rental_rate, f.replacement_cost, f.special_features
FROM sakila.film f
JOIN sakila.language lang        ON lang.language_id  = f.language_id
LEFT JOIN sakila.language olang  ON olang.language_id = f.original_language_id
LEFT JOIN sakila.film_category fc ON fc.film_id = f.film_id
LEFT JOIN sakila.category cat     ON cat.category_id = fc.category_id
ON DUPLICATE KEY UPDATE title=VALUES(title), category_name=VALUES(category_name),
  language_name=VALUES(language_name), rating=VALUES(rating), rental_rate=VALUES(rental_rate),
  replacement_cost=VALUES(replacement_cost), rental_duration_days=VALUES(rental_duration_days);

-- ---- 4b. dim_actor + bridge ----
INSERT INTO dim_actor (actor_id, full_name)
SELECT actor_id, CONCAT(first_name,' ',last_name) FROM sakila.actor
ON DUPLICATE KEY UPDATE full_name = VALUES(full_name);

INSERT IGNORE INTO bridge_film_actor (film_key, actor_key)
SELECT df.film_key, da.actor_key
FROM sakila.film_actor fa
JOIN dim_film  df ON df.film_id  = fa.film_id
JOIN dim_actor da ON da.actor_id = fa.actor_id;

-- ---- 5. fact_rental (incremental: only rentals not yet loaded) ----
INSERT INTO fact_rental (rental_id, rental_date_key, return_date_key, customer_key, film_key,
                         store_key, staff_key, rental_count, rental_duration_days_actual,
                         is_returned, is_late, days_late)
SELECT r.rental_id,
       DATE_FORMAT(r.rental_date,'%Y%m%d') + 0,
       COALESCE(DATE_FORMAT(r.return_date,'%Y%m%d') + 0, 0),          -- not returned -> Unknown date
       dc.customer_key, df.film_key, ds.store_key, dst.staff_key,
       1,
       DATEDIFF(r.return_date, r.rental_date),                         -- NULL if not returned
       r.return_date IS NOT NULL,
       COALESCE(DATEDIFF(r.return_date, r.rental_date) > f.rental_duration, 0),
       GREATEST(COALESCE(DATEDIFF(r.return_date, r.rental_date) - f.rental_duration, 0), 0)
FROM sakila.rental r
JOIN sakila.inventory i ON i.inventory_id = r.inventory_id
JOIN sakila.film f      ON f.film_id      = i.film_id
JOIN dim_film df        ON df.film_id     = f.film_id
JOIN dim_store ds       ON ds.store_id    = i.store_id
JOIN dim_customer dc    ON dc.customer_id = r.customer_id          -- point-in-time (SCD2) lookup
                       AND DATE(r.rental_date) BETWEEN dc.effective_from AND dc.effective_to
JOIN dim_staff dst      ON dst.staff_id   = r.staff_id AND dst.is_current = 1
WHERE NOT EXISTS (SELECT 1 FROM fact_rental fr WHERE fr.rental_id = r.rental_id);

-- ---- 6. fact_payment ----
INSERT INTO fact_payment (payment_id, rental_id, payment_date_key, customer_key, staff_key,
                          store_key, film_key, amount, payment_count)
SELECT p.payment_id, p.rental_id,
       DATE_FORMAT(p.payment_date,'%Y%m%d') + 0,
       fr.customer_key, dst.staff_key,
       COALESCE(fr.store_key, ds.store_key),
       COALESCE(fr.film_key, 0),                                       -- payment without rental -> Unknown film
       p.amount, 1
FROM sakila.payment p
LEFT JOIN fact_rental fr ON fr.rental_id = p.rental_id
JOIN dim_staff dst       ON dst.staff_id = p.staff_id AND dst.is_current = 1
JOIN sakila.staff s      ON s.staff_id   = p.staff_id
JOIN dim_store ds        ON ds.store_id  = s.store_id
WHERE fr.customer_key IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM fact_payment fp WHERE fp.payment_id = p.payment_id);

-- ---- 7. fact_inventory_snapshot (run once per load date) ----
INSERT IGNORE INTO fact_inventory_snapshot
SELECT DATE_FORMAT(CURDATE(),'%Y%m%d') + 0, df.film_key, ds.store_key,
       COUNT(*),
       SUM(EXISTS (SELECT 1 FROM sakila.rental r WHERE r.inventory_id = i.inventory_id AND r.return_date IS NULL)),
       COUNT(*) - SUM(EXISTS (SELECT 1 FROM sakila.rental r WHERE r.inventory_id = i.inventory_id AND r.return_date IS NULL))
FROM sakila.inventory i
JOIN dim_film df  ON df.film_id  = i.film_id
JOIN dim_store ds ON ds.store_id = i.store_id
GROUP BY df.film_key, ds.store_key;
