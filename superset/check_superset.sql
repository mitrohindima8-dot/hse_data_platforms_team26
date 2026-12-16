\pset pager off
\echo '=== Tables and distribution policies ==='
\d team26.team26_taxi
\d team26.team26_daily
\d public.taxi_zones
\echo '=== Row counts ==='
SELECT 'team26.team26_taxi' AS relation, count(*) AS rows FROM team26.team26_taxi
UNION ALL SELECT 'team26.team26_daily', count(*) FROM team26.team26_daily
UNION ALL SELECT 'public.taxi_zones', count(*) FROM public.taxi_zones;
\echo '=== Taxi rows per segment (raw table) ==='
SELECT gp_segment_id AS segment, count(*) AS rows,
       round(100.0 * count(*) / sum(count(*)) OVER (), 2) AS pct
FROM team26.team26_taxi GROUP BY 1 ORDER BY 1;
\echo '=== Distinct distribution keys ==='
SELECT count(DISTINCT pickup_at) AS distinct_pickup_at,
       count(*) FILTER (WHERE pickup_at IS NULL) AS null_pickup_at
FROM team26.team26_taxi;
\echo '=== Dashboard KPIs ==='
SELECT count(*) AS trips, round(sum(amount_cents)/100.0,2) AS revenue_usd,
       round(avg(amount_cents)/100.0,2) AS avg_check_usd,
       round(avg(trip_distance),2) AS avg_distance
FROM team26.team26_taxi
WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01';
\echo '=== Data checks ==='
WITH valid AS (SELECT * FROM team26.team26_taxi WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01')
SELECT 'January rows' AS test, count(*) AS actual, 99987 AS expected FROM valid
UNION ALL SELECT 'Excluded rows', (SELECT count(*) FROM team26.team26_taxi)-count(*),13 FROM valid
UNION ALL SELECT 'Joined rows', count(*),99987 FROM valid t LEFT JOIN public.taxi_zones z ON t.pickup_zone_id=z.location_id
UNION ALL SELECT 'Daily total',sum(trips),99987 FROM team26.team26_daily
UNION ALL SELECT 'Duplicate zone IDs',count(*)-count(DISTINCT location_id),0 FROM public.taxi_zones;
\echo '=== Trips by hour ==='
SELECT extract(hour FROM pickup_at)::integer AS hour, count(*) AS trips FROM team26.team26_taxi WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01' GROUP BY 1 ORDER BY 1;
\echo '=== Trips by borough ==='
SELECT coalesce(z.borough,'Unknown') AS borough, count(*) AS trips FROM team26.team26_taxi t LEFT JOIN public.taxi_zones z ON t.pickup_zone_id=z.location_id WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01' GROUP BY 1 ORDER BY 2 DESC;
\echo '=== Top ten zones ==='
SELECT coalesce(z.zone,'Unknown') AS zone, count(*) AS trips FROM team26.team26_taxi t LEFT JOIN public.taxi_zones z ON t.pickup_zone_id=z.location_id WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01' GROUP BY 1 ORDER BY 2 DESC LIMIT 10;
\echo '=== Revenue by vendor ==='
SELECT vendor_id, round(sum(amount_cents)/100.0,2) AS revenue_usd FROM team26.team26_taxi WHERE pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01' GROUP BY 1 ORDER BY 2 DESC;
\echo '=== Table and index sizes on primary segments (bytes) ==='
SELECT sotaidschemaname AS schema, sotaidtablename AS relation,
       sotaidtablesize AS table_bytes, sotaididxsize AS index_bytes,
       pg_size_pretty((coalesce(sotaidtablesize,0)+coalesce(sotaididxsize,0))::bigint) AS total_size
FROM gp_toolkit.gp_size_of_table_and_indexes_disk
WHERE (sotaidschemaname='team26' AND sotaidtablename IN ('team26_taxi','team26_daily'))
   OR (sotaidschemaname='public' AND sotaidtablename='taxi_zones')
ORDER BY 1,2;
