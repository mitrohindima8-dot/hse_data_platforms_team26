\set ON_ERROR_STOP on
SET client_min_messages = warning;

-- 1. поездки, выручка и дистанция по поставщикам
SELECT vendor_id,
       count(*) AS trips,
       round(sum(amount_cents) / 100.0, 2) AS revenue_usd,
       round(avg(trip_distance), 2) AS avg_distance
FROM team26.team26_taxi
GROUP BY vendor_id
ORDER BY trips DESC;

-- 2. топ-10 зон посадки, join со справочником
SELECT z.borough,
       z.zone,
       count(*) AS trips,
       round(sum(t.amount_cents) / 100.0, 2) AS revenue_usd,
       round(avg(t.trip_distance), 2) AS avg_distance
FROM team26.team26_taxi t
JOIN public.taxi_zones z ON z.location_id = t.pickup_zone_id
GROUP BY z.borough, z.zone
ORDER BY trips DESC
LIMIT 10;

-- 3. доля поездок по районам города, join со справочником
SELECT coalesce(z.borough, 'N/A') AS borough,
       count(*) AS trips,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS trips_pct,
       round(avg(t.amount_cents) / 100.0, 2) AS avg_check_usd
FROM team26.team26_taxi t
JOIN public.taxi_zones z ON z.location_id = t.pickup_zone_id
GROUP BY coalesce(z.borough, 'N/A')
ORDER BY trips DESC;
