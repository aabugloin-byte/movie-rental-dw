USE sakila_dw;
-- Q1 Most rented films
SELECT f.title, SUM(r.rental_count) rentals FROM fact_rental r JOIN dim_film f USING(film_key) GROUP BY f.title ORDER BY rentals DESC LIMIT 10;
-- Q3 Popular categories
SELECT f.category_name, COUNT(*) rentals FROM fact_rental r JOIN dim_film f USING(film_key) GROUP BY f.category_name ORDER BY rentals DESC;
-- Q5 Revenue per store
SELECT s.store_id, l.city, SUM(p.amount) revenue FROM fact_payment p JOIN dim_store s USING(store_key) JOIN dim_location l ON l.location_key=s.location_key GROUP BY s.store_id, l.city;
-- Q9 Revenue by year/month
SELECT d.year_number, d.month_number, SUM(p.amount) revenue FROM fact_payment p JOIN dim_date d ON d.date_key=p.payment_date_key GROUP BY 1,2 ORDER BY 1,2;
-- Q11 Revenue by customer country
SELECT l.country, SUM(p.amount) revenue FROM fact_payment p JOIN dim_customer c USING(customer_key) JOIN dim_location l ON l.location_key=c.location_key GROUP BY l.country ORDER BY revenue DESC LIMIT 10;
-- Q13 Late return rate per category
SELECT f.category_name, ROUND(100*AVG(r.is_late),1) pct_late FROM fact_rental r JOIN dim_film f USING(film_key) WHERE r.is_returned GROUP BY f.category_name ORDER BY pct_late DESC;
-- Q10 Staff performance
SELECT st.full_name, COUNT(*) rentals FROM fact_rental r JOIN dim_staff st USING(staff_key) GROUP BY st.full_name;
-- Revenue by actor (through the bridge)
SELECT a.full_name, SUM(p.amount) revenue FROM fact_payment p JOIN bridge_film_actor b USING(film_key) JOIN dim_actor a USING(actor_key) GROUP BY a.full_name ORDER BY revenue DESC LIMIT 10;
