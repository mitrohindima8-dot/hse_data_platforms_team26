\set ON_ERROR_STOP on

WITH counts AS (
    SELECT count(*) AS taxi_rows,
           count(*) FILTER (WHERE gp_segment_id = 0) AS segment_0_rows,
           count(*) FILTER (WHERE gp_segment_id = 1) AS segment_1_rows
    FROM team26.team26_taxi
)
SELECT taxi_rows,
       :'csv_rows'::bigint AS csv_rows,
       segment_0_rows,
       segment_1_rows,
       taxi_rows = :'csv_rows'::bigint AS counts_match,
       (least(segment_0_rows, segment_1_rows) > 0 AND
        greatest(segment_0_rows, segment_1_rows) <= 2 * least(segment_0_rows, segment_1_rows)) AS skew_ok
FROM counts
\gset

\echo taxi_rows=:taxi_rows csv_rows=:csv_rows counts_match=:counts_match
\echo segment_0_rows=:segment_0_rows segment_1_rows=:segment_1_rows skew_ok=:skew_ok

\if :counts_match
\else
    DO $$ BEGIN RAISE EXCEPTION 'Число строк внутренней таблицы не совпало с CSV'; END $$;
\endif

\if :skew_ok
\else
    DO $$ BEGIN RAISE EXCEPTION 'Проверка распределения по сегментам не пройдена'; END $$;
\endif
