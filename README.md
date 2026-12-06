# Movie Rental Data Warehouse – High-Level Design (from Sakila OLTP)

## 1. Introduction
The source system is the **Sakila** OLTP database (MySQL): 16 normalized tables used for daily operations (registering customers, renting films, taking payments). It is optimized for fast inserts/updates and data integrity (3NF), so analytical questions need many joins (e.g. revenue by category = payment → rental → inventory → film → film_category → category).

The proposed **data warehouse** is optimized for reading and analysis: denormalized dimensions, fact tables with numeric measures, history tracking, and a date dimension.

| | OLTP (Sakila) | Data Warehouse (sakila_dw) |
|---|---|---|
| Purpose | Run the business | Analyze the business |
| Design | Normalized (3NF) | Dimensional (star / hybrid) |
| Queries | Short, single-row | Large aggregations |
| Data | Current | Historical |

## 2. Business Questions
| # | Question | Why it matters |
|---|---|---|
| 1 | Which films are rented most? | Purchasing / inventory decisions |
| 2 | Which films & categories generate the most revenue? | Focus marketing and stock on profitable titles |
| 3 | Which categories / ratings are most popular? | Understand customer taste |
| 4 | Which stores have the most rentals and revenue? | Compare store performance |
| 5 | Which customers rent most / pay most? | Loyalty programs, VIP identification |
| 6 | How do rentals and revenue change by month, quarter, year, weekday? | Seasonality, forecasting, staffing |
| 7 | Which staff members process most rentals/payments? | Staff performance |
| 8 | Which cities/countries have the most active customers? | Expansion decisions |
| 9 | What is the average rental duration per film/category? | Pricing and rental-period policy |
| 10 | Which films are returned late most often? How many are not returned? | Late-fee policy, losses |
| 11 | How many copies of each film are available per store? | Inventory balancing |
| 12 | Which actors appear in the highest-earning films? | Promotion / licensing |

## 3. Dimensional Model Design
### 3.1 Selected Business Processes
1. **Renting a film** (rental table) 2. **Paying for a rental** (payment table) 3. **Holding inventory** (inventory + open rentals).

### 3.2 Fact Tables
| Fact | Process | Grain | Measures | Dimensions |
|---|---|---|---|---|
| `fact_rental` | Film rental | One row per rental transaction | rental_count (=1), actual duration (days), is_returned, is_late, days_late | Date (rental), Date (return, role-playing), Customer, Film, Store, Staff; degenerate: rental_id |
| `fact_payment` | Payment | One row per payment | amount (revenue), payment_count | Date, Customer, Film, Store, Staff; degenerate: payment_id, rental_id |
| `fact_inventory_snapshot` | Inventory (periodic snapshot) | One row per film per store per snapshot date | copies_total, copies_rented_out, copies_available (semi-additive) | Date, Film, Store |

Rental and payment are **separate** facts because they have different grains (a rental can have several payments, and payments may exist without rental) and different measures.

### 3.3 Dimension Tables
| Dimension | Main attributes | Source OLTP tables | Purpose | SCD |
|---|---|---|---|---|
| `dim_date` | date_key, date, day, week, month, quarter, year, is_weekend | generated | Time analysis; role-playing (rental/return/payment/snapshot) | – |
| `dim_customer` | customer_key, customer_id, full_name, email, is_active, create_date, location_key, effective_from/to, is_current | customer | Who rents | **Type 2** (address/status changes) |
| `dim_film` | film_key, film_id, title, category, language, original language, rating, length (+band), rental_duration, rental_rate, replacement_cost, special_features | film, film_category, category, language | What is rented (category & language flattened) | Type 1 |
| `dim_actor` | actor_key, actor_id, full_name | actor | Actor analysis | Type 1 |
| `bridge_film_actor` | film_key, actor_key | film_actor | Resolves many-to-many film↔actor | – |
| `dim_store` | store_key, store_id, manager_name, location_key | store, staff (manager), address | Store analysis | Type 1 |
| `dim_staff` | staff_key, staff_id, full_name, email, is_active, effective_from/to, is_current | staff | Staff performance (passwords/pictures excluded) | **Type 2** |
| `dim_location` | location_key, address_id, address, district, postal_code, city, country | address, city, country | Geography, shared by customer and store | Type 1 |

**Shared (conformed) dimensions:** Date, Customer, Film, Store, Staff are used by both rental and payment facts, enabling drill-across (e.g. rentals vs revenue per store per month).

**Star, snowflake or hybrid?** **Hybrid.** Mostly a star (category/language folded into dim_film; city/country folded into dim_location). Two deliberate exceptions: `dim_location` is an outrigger shared by customer and store (avoids duplicating address data), and `bridge_film_actor` handles the many-to-many actors.
Film↔category is 1:1 in this data (each film has exactly one category), so it is safely flattened into dim_film; if a film could have several categories a bridge would be needed, like for actors.

## 4. Dimensional Model Diagram
![Dimensional model](diagrams/dimensional_model.png)

Source: `diagrams/dimensional_model.mmd` (Mermaid). Full DDL: `sql/01_create_dw_schema.sql`.

## 5. ETL Design (`sql/02_etl_load.sql`)
### 5.1 Extract
| Source table | Why needed |
|---|---|
| rental | Rental events → fact_rental (dates, customer, staff, inventory) |
| payment | Revenue events → fact_payment |
| customer | dim_customer |
| film, film_category, category, language | dim_film |
| inventory | Links a rental to a film and a store; inventory snapshot |
| store, staff | dim_store, dim_staff (manager name) |
| address, city, country | dim_location |
| actor, film_actor | dim_actor and bridge |

(`film_text` is ignored: duplicate of film title/description.) Extraction: full load first, then **incremental** using `last_update` / new `rental_id` and `payment_id` values.

### 5.2 Transform
- **Joins:** address+city+country → dim_location; film+category+language → dim_film; store+manager staff → dim_store.
- **Names:** first_name + last_name → full_name; proper-case customer names; lower-case, trimmed emails.
- **Cleaning:** trim text, empty postal code → NULL, remove duplicates, drop sensitive columns (password, picture).
- **Surrogate keys:** each dimension gets an AUTO_INCREMENT surrogate key; business keys (e.g. `customer_id`) kept for lookups.
- **Date keys:** `rental_date`, `return_date`, `payment_date` → `yyyymmdd` integers pointing to dim_date.
- **Measures:** `rental_count = 1`; actual duration = `DATEDIFF(return_date, rental_date)`; revenue = payment.amount.
- **Missing return date:** not-returned rentals get `return_date_key = 0` (“Unknown” member), `is_returned = 0`, duration NULL, not counted as late.
- **Late return:** `is_late = actual_duration > film.rental_duration`; `days_late = actual − allowed`.
- **Many-to-many:** film_actor → bridge table; film_category flattened into dim_film.
- **Payments without rental** (rental_id NULL): film_key = 0 (“Unknown film”).
- **History:** customer and staff are SCD Type 2 (new row + effective dates when address/name/status change); facts look up the version valid at the rental date. Film/store/location use Type 1 (overwrite).
- **Standardization:** consistent text case/trim for city, country, language, rating; boolean flags for status.

### 5.3 Load
1. **Order:** dim_date → dim_location → dim_customer, dim_staff, dim_store → dim_film, dim_actor, bridge → fact_rental → fact_payment → fact_inventory_snapshot. Dimensions go first because fact rows need the dimension surrogate keys (foreign keys).
2. **Surrogate keys:** generated by the warehouse (AUTO_INCREMENT) when a dimension row is inserted. Facts get them by joining on the business key (point-in-time join for SCD2).
3. **New records:** dimensions insert business keys not yet present; facts insert rentals/payments whose ID is not already in the fact (`NOT EXISTS`) – re-running is safe (idempotent).
4. **Changed records:** SCD1 → `ON DUPLICATE KEY UPDATE`; SCD2 → expire the current row (`effective_to`, `is_current = 0`) and insert a new current row.
5. **Quality checks:** run `sql/03_data_quality_checks.sql` after the load; failures stop/flag the batch.

## 6. Data Quality Considerations (`sql/03_data_quality_checks.sql`)
1. Row counts of rental/payment in the source equal those in the facts.
2. SUM(amount) matches between source and warehouse.
3. No orphan foreign keys (every fact key exists in its dimension).
4. Return date is not earlier than rental date.
5. Payment amount is not NULL or negative.
6. No duplicate business keys (rental_id, payment_id).
7. Exactly one current row per customer/staff in SCD2 dimensions.
8. Every film has a category and language (otherwise “Unknown”).

## 7. Conclusion
The design turns the 16-table Sakila schema into three facts (rental, payment, inventory snapshot) and eight dimensions sharing conformed dimensions. It answers the business questions with simple joins: popular films and categories, revenue per store/staff/city/time, customer value, late returns and stock availability. The ETL loads dimensions first, then facts, handles missing returns and many-to-many relations, preserves customer/staff history, and checks data quality, giving managers a reliable base for decisions on inventory, pricing, staffing and store performance.

`sql/04_sample_analytical_queries.sql` shows example queries on the warehouse.

> Note: SQL targets MySQL 8 (run the Sakila dump first, then files 01 → 02 → 03). Written as a design assignment; scripts were not executed against a live database in the authoring environment.
