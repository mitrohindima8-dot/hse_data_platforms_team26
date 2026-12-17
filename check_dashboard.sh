#!/bin/bash
set -e

cd "$(dirname "$0")"
source /usr/cloudberry-db/cloudberry-env.sh

curl -fsS --max-time 10 http://127.0.0.1:18126/health
echo
stat -c '%s bytes %n' /srv/gpfdist/taxi_small.csv

python3 - <<'PY'
import sqlite3
from pathlib import Path

path = Path.home() / "superset-hw7/superset.db"
db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
charts = db.execute("""
    SELECT s.slice_name
    FROM dashboards d
    JOIN dashboard_slices ds ON ds.dashboard_id = d.id
    JOIN slices s ON s.id = ds.slice_id
    JOIN tables t ON t.id = s.datasource_id
    WHERE d.slug = 'user26' AND d.published = 1
      AND t.table_name = 'user26_taxi_analysis'
    ORDER BY s.id
""").fetchall()

for name, in charts:
    print(name)
if len(charts) != 8:
    raise SystemExit(f"Графиков: {len(charts)} из 8")
PY

psql -X -h team-05-nn -U team26 -d idp -v ON_ERROR_STOP=1 -f superset/check_superset.sql
