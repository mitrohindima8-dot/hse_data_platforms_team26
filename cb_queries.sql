-- запросы для дашборда по такси, источник cloudberry (дз 6)
-- таблицы team26.team26_taxi, team26.team26_daily, public.taxi_zones
-- битые даты (2002, 2009, 2023) отсекаю как в витрине, только январь 2024

-- 1 kpi для big number
SELECT count(*) AS trips,
       round(sum(amount_cents) / 100.0, 2) AS revenue_usd,
       round(avg(amount_cents) / 100.0, 2) AS avg_check_usd,
       round(avg(trip_distance), 2) AS avg_distance
FROM team26.team26_taxi
WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01';

-- 2 динамика поездок по часам (line chart)
SELECT date_trunc('hour', pickup_at) AS pickup_hour,
       count(*) AS trips,
       round(sum(amount_cents) / 100.0, 2) AS revenue_usd
FROM team26.team26_taxi
WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01'
GROUP BY 1
ORDER BY 1;

-- 3 динамика по дням из витрины (table или bar)
SELECT pickup_day, trips, revenue_usd, avg_distance
FROM team26.team26_daily
ORDER BY pickup_day;

-- 4 топ 10 зон посадки (bar chart, join со справочником)
SELECT z.zone,
       z.borough,
       count(*) AS trips,
       round(sum(t.amount_cents) / 100.0, 2) AS revenue_usd
FROM team26.team26_taxi t
JOIN public.taxi_zones z ON z.location_id = t.pickup_zone_id
WHERE t.pickup_at >= '2024-01-01' AND t.pickup_at < '2024-02-01'
GROUP BY z.zone, z.borough
ORDER BY trips DESC
LIMIT 10;

-- 5 распределение по районам (pie, join со справочником)
-- у зон 264 и 265 района нет, пишу N/A
SELECT coalesce(nullif(z.borough, ''), 'N/A') AS borough,
       count(*) AS trips,
       round(100.0 * count(*) / sum(count(*)) OVER (), 2) AS share_pct,
       round(avg(t.amount_cents) / 100.0, 2) AS avg_check_usd
FROM team26.team26_taxi t
LEFT JOIN public.taxi_zones z ON z.location_id = t.pickup_zone_id
WHERE t.pickup_at >= '2024-01-01' AND t.pickup_at < '2024-02-01'
GROUP BY 1
ORDER BY trips DESC;

-- 6 распределение поездок по дальности (bar chart)
SELECT CASE WHEN trip_distance < 1 THEN '1) до 1 мили'
            WHEN trip_distance < 3 THEN '2) 1-3 мили'
            WHEN trip_distance < 5 THEN '3) 3-5 миль'
            WHEN trip_distance < 10 THEN '4) 5-10 миль'
            ELSE '5) 10+ миль' END AS distance_group,
       count(*) AS trips,
       round(avg(amount_cents) / 100.0, 2) AS avg_check_usd
FROM team26.team26_taxi
WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01'
GROUP BY 1
ORDER BY 1;

-- 7 сравнение перевозчиков (table или bar)
SELECT vendor_id,
       count(*) AS trips,
       round(sum(amount_cents) / 100.0, 2) AS revenue_usd,
       round(avg(amount_cents) / 100.0, 2) AS avg_check_usd,
       round(avg(extract(epoch FROM dropoff_at - pickup_at) / 60)::numeric, 1) AS avg_minutes
FROM team26.team26_taxi
WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01'
GROUP BY vendor_id
ORDER BY vendor_id;
