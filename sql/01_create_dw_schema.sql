-- =====================================================================
-- Movie Rental Data Warehouse  (target: MySQL 8, source: Sakila OLTP)
-- Hybrid schema: star schema + 1 outrigger (dim_location) + 1 bridge
-- =====================================================================
DROP DATABASE IF EXISTS sakila_dw;
CREATE DATABASE sakila_dw CHARACTER SET utf8mb4;
USE sakila_dw;

-- ---------- DIMENSIONS ----------
CREATE TABLE dim_date (
  date_key        INT PRIMARY KEY,            -- yyyymmdd, e.g. 20050524 ; 0 = Unknown/Not returned
  full_date       DATE,
  day_of_month    TINYINT,
  day_name        VARCHAR(10),
  day_of_week     TINYINT,
  week_of_year    TINYINT,
  month_number    TINYINT,
  month_name      VARCHAR(10),
  quarter_number  TINYINT,
  year_number     SMALLINT,
  is_weekend      BOOLEAN
);

CREATE TABLE dim_location (
  location_key  INT AUTO_INCREMENT PRIMARY KEY,   -- surrogate key
  address_id    SMALLINT UNSIGNED NOT NULL,       -- business key
  address       VARCHAR(50),
  district      VARCHAR(20),
  postal_code   VARCHAR(10),
  city          VARCHAR(50),
  country       VARCHAR(50),
  UNIQUE KEY uk_location_bk (address_id)
);

CREATE TABLE dim_customer (                       -- SCD Type 2
  customer_key   INT AUTO_INCREMENT PRIMARY KEY,  -- surrogate key
  customer_id    SMALLINT UNSIGNED NOT NULL,      -- business key
  full_name      VARCHAR(91),
  email          VARCHAR(50),
  is_active      BOOLEAN,
  create_date    DATE,
  location_key   INT,
  effective_from DATE NOT NULL,
  effective_to   DATE NOT NULL DEFAULT '9999-12-31',
  is_current     BOOLEAN NOT NULL DEFAULT 1,
  FOREIGN KEY (location_key) REFERENCES dim_location(location_key),
  KEY idx_cust_bk (customer_id, is_current)
);

CREATE TABLE dim_film (                           -- SCD Type 1 (+ category & language flattened)
  film_key          INT AUTO_INCREMENT PRIMARY KEY,
  film_id           SMALLINT UNSIGNED NOT NULL,
  title             VARCHAR(128),
  description       TEXT,
  release_year      SMALLINT,
  category_name     VARCHAR(25),
  language_name     VARCHAR(20),
  original_language VARCHAR(20),
  rating            VARCHAR(10),
  length_minutes    SMALLINT,
  length_band       VARCHAR(15),                 -- Short / Medium / Long
  rental_duration_days TINYINT,                  -- allowed days (used for late-return rule)
  rental_rate       DECIMAL(4,2),
  replacement_cost  DECIMAL(5,2),
  special_features  VARCHAR(100),
  UNIQUE KEY uk_film_bk (film_id)
);

CREATE TABLE dim_actor (
  actor_key  INT AUTO_INCREMENT PRIMARY KEY,
  actor_id   SMALLINT UNSIGNED NOT NULL,
  full_name  VARCHAR(91),
  UNIQUE KEY uk_actor_bk (actor_id)
);

CREATE TABLE bridge_film_actor (                  -- many-to-many film <-> actor
  film_key  INT NOT NULL,
  actor_key INT NOT NULL,
  PRIMARY KEY (film_key, actor_key),
  FOREIGN KEY (film_key)  REFERENCES dim_film(film_key),
  FOREIGN KEY (actor_key) REFERENCES dim_actor(actor_key)
);

CREATE TABLE dim_staff (                          -- SCD Type 2
  staff_key      INT AUTO_INCREMENT PRIMARY KEY,
  staff_id       TINYINT UNSIGNED NOT NULL,
  full_name      VARCHAR(91),
  email          VARCHAR(50),
  is_active      BOOLEAN,
  effective_from DATE NOT NULL,
  effective_to   DATE NOT NULL DEFAULT '9999-12-31',
  is_current     BOOLEAN NOT NULL DEFAULT 1,
  KEY idx_staff_bk (staff_id, is_current)
);

CREATE TABLE dim_store (
  store_key     INT AUTO_INCREMENT PRIMARY KEY,
  store_id      TINYINT UNSIGNED NOT NULL,
  manager_name  VARCHAR(91),
  location_key  INT,
  UNIQUE KEY uk_store_bk (store_id),
  FOREIGN KEY (location_key) REFERENCES dim_location(location_key)
);

-- ---------- FACT TABLES ----------
-- Grain: one row per rental transaction
CREATE TABLE fact_rental (
  rental_key        INT AUTO_INCREMENT PRIMARY KEY,
  rental_id         INT NOT NULL,                 -- degenerate dimension
  rental_date_key   INT NOT NULL,
  return_date_key   INT NOT NULL,                 -- 0 = not returned yet
  customer_key      INT NOT NULL,
  film_key          INT NOT NULL,
  store_key         INT NOT NULL,                 -- store that owns the inventory copy
  staff_key         INT NOT NULL,
  rental_count      TINYINT NOT NULL DEFAULT 1,
  rental_duration_days_actual SMALLINT NULL,      -- NULL while not returned
  is_returned       BOOLEAN NOT NULL,
  is_late           BOOLEAN NOT NULL,
  days_late         SMALLINT NOT NULL DEFAULT 0,
  UNIQUE KEY uk_rental_bk (rental_id),
  FOREIGN KEY (rental_date_key) REFERENCES dim_date(date_key),
  FOREIGN KEY (return_date_key) REFERENCES dim_date(date_key),
  FOREIGN KEY (customer_key)    REFERENCES dim_customer(customer_key),
  FOREIGN KEY (film_key)        REFERENCES dim_film(film_key),
  FOREIGN KEY (store_key)       REFERENCES dim_store(store_key),
  FOREIGN KEY (staff_key)       REFERENCES dim_staff(staff_key)
);

-- Grain: one row per payment
CREATE TABLE fact_payment (
  payment_key      INT AUTO_INCREMENT PRIMARY KEY,
  payment_id       INT NOT NULL,                  -- degenerate dimension
  rental_id        INT NULL,                      -- degenerate dimension (link back to rental)
  payment_date_key INT NOT NULL,
  customer_key     INT NOT NULL,
  staff_key        INT NOT NULL,
  store_key        INT NOT NULL,
  film_key         INT NOT NULL,                  -- 0-row 'Unknown' film if payment has no rental
  amount           DECIMAL(5,2) NOT NULL,         -- additive measure (revenue)
  payment_count    TINYINT NOT NULL DEFAULT 1,
  UNIQUE KEY uk_payment_bk (payment_id),
  FOREIGN KEY (payment_date_key) REFERENCES dim_date(date_key),
  FOREIGN KEY (customer_key)     REFERENCES dim_customer(customer_key),
  FOREIGN KEY (staff_key)        REFERENCES dim_staff(staff_key),
  FOREIGN KEY (store_key)        REFERENCES dim_store(store_key),
  FOREIGN KEY (film_key)         REFERENCES dim_film(film_key)
);

-- Periodic snapshot. Grain: one row per film per store per snapshot date
CREATE TABLE fact_inventory_snapshot (
  snapshot_date_key INT NOT NULL,
  film_key          INT NOT NULL,
  store_key         INT NOT NULL,
  copies_total      INT NOT NULL,
  copies_rented_out INT NOT NULL,
  copies_available  INT NOT NULL,
  PRIMARY KEY (snapshot_date_key, film_key, store_key),
  FOREIGN KEY (snapshot_date_key) REFERENCES dim_date(date_key),
  FOREIGN KEY (film_key)  REFERENCES dim_film(film_key),
  FOREIGN KEY (store_key) REFERENCES dim_store(store_key)
);

-- Unknown members (for missing / not-yet-happened values)
INSERT INTO dim_date (date_key, full_date, day_name, month_name, year_number) VALUES (0, NULL, 'Unknown','Unknown',0);
INSERT INTO dim_film (film_key, film_id, title, category_name, language_name) VALUES (0, 0, 'Unknown', 'Unknown', 'Unknown');
