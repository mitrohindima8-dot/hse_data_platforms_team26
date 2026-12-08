-- Читает внешнюю таблицу через gpfdist и сравнивает число строк со счётчиком CSV.
-- Значение csv_rows передаётся через psql -v.
SET client_min_messages = warning;

SELECT count(*) AS external_rows,
       :'csv_rows'::bigint AS csv_rows,
       count(*) = :'csv_rows'::bigint AS counts_match
FROM team26.team26_ext
\gset

\echo external_rows=:external_rows csv_rows=:csv_rows counts_match=:counts_match
-- При расхождении завершает проверку с ошибкой, если включён ON_ERROR_STOP.
\if :counts_match
\else
    DO $$
    BEGIN
        RAISE EXCEPTION 'Число строк внешней таблицы не совпало с CSV';
    END;
    $$;
\endif
