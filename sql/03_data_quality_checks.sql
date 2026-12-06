-- Data quality rules (run after load; every query should return 0 rows / 0)
USE sakila_dw;
-- DQ1 Row counts reconcile with source
SELECT (SELECT COUNT(*) FROM sakila.rental)  - (SELECT COUNT(*) FROM fact_rental)  AS rental_diff,
       (SELECT COUNT(*) FROM sakila.payment) - (SELECT COUNT(*) FROM fact_payment) AS payment_diff;
-- DQ2 Revenue reconciles
SELECT (SELECT SUM(amount) FROM sakila.payment) - (SELECT SUM(amount) FROM fact_payment) AS revenue_diff;
-- DQ3 No orphan foreign keys
SELECT COUNT(*) AS orphan_rentals FROM fact_rental f LEFT JOIN dim_customer c ON c.customer_key=f.customer_key WHERE c.customer_key IS NULL;
-- DQ4 Return date never before rental date
SELECT COUNT(*) AS bad_dates FROM fact_rental WHERE return_date_key <> 0 AND return_date_key < rental_date_key;
-- DQ5 No negative / NULL payments
SELECT COUNT(*) AS bad_amounts FROM fact_payment WHERE amount IS NULL OR amount < 0;
-- DQ6 No duplicate business keys
SELECT rental_id, COUNT(*) FROM fact_rental GROUP BY rental_id HAVING COUNT(*)>1;
-- DQ7 Exactly one current version per customer
SELECT customer_id, SUM(is_current) FROM dim_customer GROUP BY customer_id HAVING SUM(is_current)<>1;
-- DQ8 Every film has a category
SELECT COUNT(*) AS films_without_category FROM dim_film WHERE film_key<>0 AND category_name='Unknown';
