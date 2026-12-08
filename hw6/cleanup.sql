\set ON_ERROR_STOP on
SET client_min_messages = warning;

DROP EXTERNAL TABLE IF EXISTS team26.team26_ext;

-- что осталось в схеме и сколько занимает
SELECT c.relname,
       c.relkind,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS size
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'team26' AND c.relname LIKE 'team26%'
ORDER BY c.relname;
