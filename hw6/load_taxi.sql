\set ON_ERROR_STOP on

BEGIN;

CREATE TABLE IF NOT EXISTS team26.team26_taxi (LIKE team26.team26_ext)
DISTRIBUTED BY (pickup_at);

TRUNCATE TABLE team26.team26_taxi;

INSERT INTO team26.team26_taxi
SELECT * FROM team26.team26_ext;

COMMIT;
