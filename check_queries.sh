#!/bin/bash
#прогон и проверка запросов для дашборда
#hive через trino, запускать на team-26-en: bash check_queries.sh hive
#cloudberry, запускать на 171.22.73.82: bash check_queries.sh cb
set -e
cd "$(dirname "$0")"

ok=0
bad=0
check() {
  if [ "$2" = "$3" ]; then
    echo "OK   $1: $2"
    ok=$((ok+1))
  else
    echo "FAIL $1: $2, ожидалось $3"
    bad=$((bad+1))
  fi
}

if [ "$1" = "hive" ]; then
  T="/usr/lib/jvm/java-25-openjdk-amd64/bin/java -jar $HOME/trino-cli-484 --server http://127.0.0.1:8080 --session hive.statistics_enabled=false"
  q() { $T --output-format TSV --execute "$1" 2>/dev/null; }

  #сначала все запросы из файла, вывод в hive_result.txt
  $T --output-format ALIGNED -f hive_queries.sql > hive_result.txt 2>/dev/null
  echo "запросы выполнены, вывод в hive_result.txt"

  total=$(q "SELECT sum(deals) FROM hive.team_prefect.apartments_stats")
  check "строк в apartments_stats" "$(q "SELECT count(*) FROM hive.team_prefect.apartments_stats")" 180
  #сумма по месяцам и по городам должна совпасть с общей
  check "сделки по месяцам" "$(q "SELECT sum(d) FROM (SELECT sum(deals) d FROM hive.team_prefect.apartments_stats GROUP BY month)")" "$total"
  check "сделки по городам" "$(q "SELECT sum(d) FROM (SELECT sum(deals) d FROM hive.team_prefect.apartments_stats GROUP BY city)")" "$total"
  check "месяцев" "$(q "SELECT count(DISTINCT month) FROM hive.team_prefect.apartments_stats")" 9
  check "городов" "$(q "SELECT count(DISTINCT city) FROM hive.team_prefect.apartments_stats")" 5
  check "пустые значения" "$(q "SELECT count(*) FROM hive.team_prefect.apartments_stats WHERE city IS NULL OR deals IS NULL OR avg_price IS NULL")" 0
  check "строк в join город/месяц" "$(q "SELECT count(*) FROM (SELECT DISTINCT month, city FROM hive.team_prefect.apartments_stats)")" 45

elif [ "$1" = "cb" ]; then
  source /usr/cloudberry-db/cloudberry-env.sh
  P="psql -X -q -h team-05-nn -U team26 -d idp -v ON_ERROR_STOP=1"
  q() { $P -Atc "$1"; }
  JAN="pickup_at >= '2024-01-01' AND pickup_at < '2024-02-01'"

  $P -f cb_queries.sql > cb_result.txt
  echo "запросы выполнены, вывод в cb_result.txt"

  trips=$(q "SELECT count(*) FROM team26.team26_taxi WHERE $JAN")
  check "поездки в январе 2024" "$trips" 99987
  check "сумма витрины team26_daily" "$(q "SELECT sum(trips) FROM team26.team26_daily")" "$trips"
  check "сумма по часам" "$(q "SELECT sum(c) FROM (SELECT count(*) c FROM team26.team26_taxi WHERE $JAN GROUP BY date_trunc('hour', pickup_at)) x")" "$trips"
  #left join не должен терять поездки
  check "сумма по районам" "$(q "SELECT count(*) FROM team26.team26_taxi t LEFT JOIN public.taxi_zones z ON z.location_id = t.pickup_zone_id WHERE t.$JAN")" "$trips"
  check "зоны без справочника" "$(q "SELECT count(*) FROM team26.team26_taxi t WHERE NOT EXISTS (SELECT 1 FROM public.taxi_zones z WHERE z.location_id = t.pickup_zone_id)")" 0
  check "строк в справочнике зон" "$(q "SELECT count(*) FROM public.taxi_zones")" 265
  check "пустые суммы и даты" "$(q "SELECT count(*) FROM team26.team26_taxi WHERE amount_cents IS NULL OR pickup_at IS NULL")" 0
  #отрицательные суммы это возвраты, их не выкидываю, выручка чистая
  echo "инфо возвратов (сумма < 0): $(q "SELECT count(*) FROM team26.team26_taxi WHERE amount_cents < 0 AND $JAN")"

else
  echo "укажи источник: bash check_queries.sh hive или bash check_queries.sh cb"
  exit 1
fi

echo "итог: OK=$ok FAIL=$bad"
[ "$bad" -eq 0 ]
