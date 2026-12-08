-- Подключает командный CSV через gpfdist. Адрес передаётся через psql -v.
-- Типы и порядок столбцов соответствуют полям CSV.
SET client_min_messages = warning;

CREATE READABLE EXTERNAL TABLE team26.team26_ext (
    pickup_day      date,
    pickup_zone_id  integer,
    passenger_count numeric,
    trip_distance   numeric,
    amount_cents    integer,
    vendor_id       integer,
    pickup_at       timestamp,
    dropoff_at      timestamp
)
LOCATION (:'gpfdist_url')
FORMAT 'CSV' (HEADER DELIMITER AS ',')
ENCODING 'UTF8';
