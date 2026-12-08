#!/bin/bash
set -e

#запускаем на 171.22.73.82 от team26: bash hw6/deploy.sh

cd "$(dirname "$0")"
source /usr/cloudberry-db/cloudberry-env.sh

export SOURCE_CSV=/srv/gpfdist/taxi_small.csv
export TEAM_CSV=/srv/gpfdist/team26/taxi_small.csv
GPFDIST_URL=gpfdist://team-05-en:8081/team26/taxi_small.csv
PSQL="psql -X -q -h team-05-nn -U team26 -d idp -v ON_ERROR_STOP=1"

echo "1. Подключение"
$PSQL -f check.sql

echo "2. gpfdist"
if ! nc -z team-05-en 8081; then
    echo "Ошибка: gpfdist на порту 8081 не отвечает"
    exit 1
fi
echo "gpfdist на team-05-en:8081 доступен"

echo "3. CSV"
csv_rows=$(bash prepare.sh)
csv_size=$(du -h "$TEAM_CSV" | cut -f1)
echo "строк в CSV: $csv_rows, размер: $csv_size"

echo "4. Внешняя таблица"
$PSQL -c "DROP EXTERNAL TABLE IF EXISTS team26.team26_ext;"
$PSQL -v gpfdist_url="$GPFDIST_URL" -f create_external.sql
$PSQL -v csv_rows="$csv_rows" -f verify_external.sql

echo "5. Внутренняя таблица и сегменты"
$PSQL -f load_taxi.sql
$PSQL -v csv_rows="$csv_rows" -f verify_taxi.sql

echo "6. Аналитика"
$PSQL -f analytics.sql

echo "7. Витрина и ANALYZE"
$PSQL -f daily.sql

echo "8. Уборка"
$PSQL -f cleanup.sql
rm -f "$TEAM_CSV"
echo "файлы в /srv/gpfdist/team26: $(ls -A /srv/gpfdist/team26 | wc -l)"

echo "Готово"
