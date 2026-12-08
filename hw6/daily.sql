\set ON_ERROR_STOP on
SET client_min_messages = warning;

DROP TABLE IF EXISTS team26.team26_daily;

-- витрина по дням, только январь 2024 (13 строк в файле с битыми датами)
-- дней мало, поэтому distributed randomly, а не по pickup_day
CREATE TABLE team26.team26_daily AS
SELECT pickup_day,
       count(*) AS trips,
       round(sum(amount_cents) / 100.0, 2) AS revenue_usd,
       round(avg(trip_distance), 2) AS avg_distance
FROM team26.team26_taxi
WHERE pickup_day >= DATE '2024-01-01' AND pickup_day < DATE '2024-02-01'
GROUP BY pickup_day
DISTRIBUTED RANDOMLY;

ANALYZE team26.team26_taxi;
ANALYZE team26.team26_daily;

SELECT * FROM team26.team26_daily ORDER BY pickup_day;
