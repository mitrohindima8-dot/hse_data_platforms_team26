#!/usr/bin/env bash
# =============================================================================
# person1_trino.sh — Часть 1: подключение источников данных через Trino
# Команда 26, VM team-26-en (10.26.0.10), Ubuntu 24.04, пользователь team.
#
# Что делает (идемпотентно, можно запускать повторно):
#   0. preflight (sudo, ресурсы)
#   A. генерирует SQL для Dashboard, README и копию скрипта в репозиторий
#   1. ставит Trino 484 ТОЛЬКО если его нет; если есть — ничего не переустанавливает
#   2. проверяет/ставит Trino CLI
#   3. проверяет каталог hive (при расхождении НЕ перезаписывает без FORCE_HIVE_CATALOG=1)
#   4. при заданных CB_* настраивает каталог Cloudberry (postgresql-коннектор)
#   5. проверяет инфраструктуру: HDFS, YARN, Metastore+PostgreSQL, HiveServer2, Prefect, Spark
#   6. инвентаризация всех каталогов Trino: схемы/таблицы/колонки/число строк
#   7. проверки качества данных apartments_stats
#   8. выполняет SQL-датасеты для Dashboard, сохраняет CSV
#   9. формирует отчёт results/<время>/report.md ; код возврата 1, если есть FAIL
#
# Запуск:   bash person1_trino.sh
# Cloudberry (если есть доступы):
#   CB_HOST=... CB_PORT=5432 CB_DB=... CB_USER=... CB_PASSWORD=... bash person1_trino.sh
# Флаги: SKIP_INSTALL=1 SKIP_BEELINE=1 SKIP_INVENTORY=1 FORCE_HIVE_CATALOG=1 MAX_TABLES=40
# Пароли в лог/отчёт/репозиторий не пишутся.
# =============================================================================
set -uo pipefail

# ------------------------------ настройки ------------------------------------
TRINO_VERSION="${TRINO_VERSION:-484}"
TRINO_HOME="/opt/trino"
TRINO_DIR="/opt/trino-server-${TRINO_VERSION}"
TRINO_ETC="${TRINO_HOME}/etc"
TRINO_DATA="/var/lib/trino"
TRINO_LOG="/var/log/trino"
JAVA25="/usr/lib/jvm/java-25-openjdk-amd64"
HADOOP_CONF="/opt/hadoop/etc/hadoop"
HIVE_CONF="/opt/hive/conf"
HMS_URI="thrift://127.0.0.1:9083"
TRINO_PORT="8080"
TRINO_URL="http://127.0.0.1:${TRINO_PORT}"
TRINO_CLI="${TRINO_CLI:-$HOME/trino-cli-${TRINO_VERSION}}"
TRINO_USER="${TRINO_USER:-team}"
NN_HOST="team-26-nn"
OUT_DIR="${OUT_DIR:-$HOME/hse_data_platforms_team26/person1_trino}"
MAX_TABLES="${MAX_TABLES:-40}"
Q_TIMEOUT="${Q_TIMEOUT:-180}"
CB_CATALOG="${CB_CATALOG:-cloudberry}"
CB_PORT="${CB_PORT:-5432}"
TS="$(date +%Y%m%d_%H%M%S)"
RES_DIR="${OUT_DIR}/results/${TS}"
SQL_DIR="${OUT_DIR}/sql"
NEED_RESTART=0

mkdir -p "$RES_DIR" "$SQL_DIR/datasets" "$OUT_DIR/scripts"
exec > >(tee -a "$RES_DIR/run.log") 2>&1

# ------------------------------ утилиты --------------------------------------
declare -a REPORT=()
PASS=0; FAILN=0; WARNN=0
_esc()  { local s="${1//|//}"; printf '%s' "${s//$'\n'/ }"; }
ok()    { PASS=$((PASS+1));   REPORT+=("| OK   | $(_esc "$1") |"); printf '  [ OK ] %s\n' "$1"; }
fail()  { FAILN=$((FAILN+1)); REPORT+=("| FAIL | $(_esc "$1") |"); printf '  [FAIL] %s\n' "$1"; }
warn()  { WARNN=$((WARNN+1)); REPORT+=("| WARN | $(_esc "$1") |"); printf '  [WARN] %s\n' "$1"; }
info()  { printf '  [INFO] %s\n' "$*"; }
step()  { printf '\n=== %s ===\n' "$*"; }
short() { tr '\n' ' ' | cut -c1-220; }
tcp()   { timeout 3 bash -c "</dev/tcp/$1/$2" 2>/dev/null; }

finish() {
  {
    echo "# Отчёт проверки (часть 1: Trino) — $(date '+%F %T')"
    echo; echo "Хост: $(hostname), Trino: ${TRINO_URL}"
    echo; echo "Итого: OK=${PASS}, WARN=${WARNN}, FAIL=${FAILN}"
    echo; echo "| Статус | Проверка |"; echo "|---|---|"
    printf '%s\n' "${REPORT[@]}"
  } >"$RES_DIR/report.md"
  ln -sfn "$RES_DIR" "$OUT_DIR/results/latest"
  printf '\n==============================================================\n'
  printf ' ИТОГ: OK=%s  WARN=%s  FAIL=%s\n' "$PASS" "$WARNN" "$FAILN"
  printf ' Отчёт:      %s/report.md\n Результаты: %s\n Репозиторий: %s\n' "$RES_DIR" "$RES_DIR" "$OUT_DIR"
  printf '==============================================================\n'
}
die() { fail "$*"; finish; exit 1; }

# SQL через Trino CLI (всегда на Java 25; JAVA_HOME глобально не меняем — Hive/Hadoop живут на Java 17)
tsql() {
  JAVA_HOME="$JAVA25" PATH="$JAVA25/bin:$PATH" timeout "$Q_TIMEOUT" \
    "$TRINO_CLI" --server "$TRINO_URL" --user "$TRINO_USER" \
    --output-format "${2:-CSV_UNQUOTED}" --execute "$1" </dev/null 2>&1
}

wait_trino() {
  local i
  for i in $(seq 1 50); do
    if curl -fs "$TRINO_URL/v1/info" 2>/dev/null | grep -q '"starting":false'; then
      [ "$(tsql 'SELECT 1')" = "1" ] && return 0
    fi
    sleep 3
  done
  return 1
}

# =============================================================================
step "0. Preflight"
[ "$EUID" -ne 0 ] || die "Запускайте от пользователя team, без sudo."
sudo -n true 2>/dev/null && ok "sudo без пароля доступен" || die "Нужен sudo без пароля"
for c in curl tar awk grep ss timeout systemctl; do command -v "$c" >/dev/null || die "Нет команды: $c"; done
avail_mb=$(free -m | awk '/^Mem:/{print $7}')
if [ "${avail_mb:-0}" -lt 400 ]; then warn "Мало доступной памяти: ${avail_mb} MiB (Trino ~0.8 GiB, без swap)"; else ok "Доступно памяти: ${avail_mb} MiB"; fi

# =============================================================================
step "A. Генерация SQL, README и копии скрипта"

cat >"$SQL_DIR/check_connections.sql" <<'SQLEOF'
SHOW CATALOGS;
SHOW SCHEMAS FROM hive;
SHOW TABLES FROM hive.team_prefect;
DESCRIBE hive.team_prefect.apartments_stats;
SELECT * FROM hive.team_prefect."apartments_stats$partitions" ORDER BY month;
SELECT count(*) AS records_count FROM hive.team_prefect.apartments_stats;
SELECT * FROM hive.team_prefect.apartments_stats LIMIT 10;
SQLEOF

# Каждый файл datasets/*.sql — ровно ОДИН запрос без ';' (готов для Superset Dataset)
cat >"$SQL_DIR/datasets/00_raw.sql" <<'SQLEOF'
SELECT
    city, rooms, deals, avg_price, avg_price_per_m2, min_price, max_price,
    month,
    CAST(CONCAT(month, '-01') AS date) AS month_start
FROM hive.team_prefect.apartments_stats
SQLEOF

cat >"$SQL_DIR/datasets/01_kpi_overview.sql" <<'SQLEOF'
-- KPI-карточки (Big Number). Цены взвешены по числу сделок.
SELECT
    COUNT(*)                                                                   AS records_count,
    COUNT(DISTINCT city)                                                       AS cities_count,
    COUNT(DISTINCT month)                                                      AS months_count,
    SUM(deals)                                                                 AS total_deals,
    ROUND(SUM(CAST(avg_price AS double) * deals) / NULLIF(SUM(deals), 0), 0)   AS weighted_avg_price,
    ROUND(SUM(avg_price_per_m2 * deals) / NULLIF(SUM(deals), 0), 0)            AS weighted_price_per_m2
FROM hive.team_prefect.apartments_stats
SQLEOF

cat >"$SQL_DIR/datasets/02_deals_share_by_city.sql" <<'SQLEOF'
-- Доля сделок по городам (Pie / Bar)
SELECT
    city,
    SUM(deals) AS total_deals,
    ROUND(100.0 * SUM(deals) / SUM(SUM(deals)) OVER (), 1) AS deals_share_pct
FROM hive.team_prefect.apartments_stats
GROUP BY city
ORDER BY total_deals DESC
SQLEOF

cat >"$SQL_DIR/datasets/03_price_by_city.sql" <<'SQLEOF'
-- Цена по городам. weighted_* — основной показатель; simple_avg_price — среднее средних (для сравнения)
SELECT
    city,
    ROUND(SUM(CAST(avg_price AS double) * deals) / NULLIF(SUM(deals), 0), 0) AS weighted_avg_price,
    ROUND(AVG(avg_price), 0)  AS simple_avg_price,
    MIN(min_price)            AS minimum_price,
    MAX(max_price)            AS maximum_price,
    SUM(deals)                AS total_deals
FROM hive.team_prefect.apartments_stats
GROUP BY city
ORDER BY weighted_avg_price DESC
SQLEOF

cat >"$SQL_DIR/datasets/04_price_per_m2_by_city.sql" <<'SQLEOF'
-- Цена за м² по городам (взвешено по сделкам)
SELECT
    city,
    ROUND(SUM(avg_price_per_m2 * deals) / NULLIF(SUM(deals), 0), 2) AS weighted_price_per_m2
FROM hive.team_prefect.apartments_stats
GROUP BY city
ORDER BY weighted_price_per_m2 DESC
SQLEOF

cat >"$SQL_DIR/datasets/05_price_by_rooms.sql" <<'SQLEOF'
-- Цена и число сделок по городу и числу комнат (Grouped Bar / Heatmap)
SELECT
    city,
    rooms,
    ROUND(SUM(CAST(avg_price AS double) * deals) / NULLIF(SUM(deals), 0), 0) AS weighted_avg_price,
    SUM(deals) AS total_deals
FROM hive.team_prefect.apartments_stats
GROUP BY city, rooms
ORDER BY city, rooms
SQLEOF

cat >"$SQL_DIR/datasets/06_deals_by_month.sql" <<'SQLEOF'
-- Динамика сделок по месяцам (Time-series line/bar)
SELECT
    month,
    CAST(CONCAT(month, '-01') AS date) AS month_start,
    SUM(deals) AS total_deals,
    SUM(deals) - LAG(SUM(deals)) OVER (ORDER BY month) AS delta_vs_prev_month
FROM hive.team_prefect.apartments_stats
GROUP BY month
ORDER BY month
SQLEOF

cat >"$SQL_DIR/datasets/07_min_max_price_by_month.sql" <<'SQLEOF'
-- Минимальная и максимальная цена по месяцам
SELECT
    month,
    CAST(CONCAT(month, '-01') AS date) AS month_start,
    MIN(min_price) AS minimum_price,
    MAX(max_price) AS maximum_price
FROM hive.team_prefect.apartments_stats
GROUP BY month
ORDER BY month
SQLEOF

cat >"$SQL_DIR/datasets/08_price_trend_by_city_month.sql" <<'SQLEOF'
-- Тренд цены по городам (линейный график: месяц × город)
SELECT
    month,
    CAST(CONCAT(month, '-01') AS date) AS month_start,
    city,
    ROUND(SUM(CAST(avg_price AS double) * deals) / NULLIF(SUM(deals), 0), 0) AS weighted_avg_price
FROM hive.team_prefect.apartments_stats
GROUP BY month, city
ORDER BY month, city
SQLEOF

cat >"$SQL_DIR/datasets/09_deals_by_city_month.sql" <<'SQLEOF'
-- Сделки по городам и месяцам (Heatmap / Stacked bar)
SELECT
    month,
    CAST(CONCAT(month, '-01') AS date) AS month_start,
    city,
    SUM(deals) AS total_deals
FROM hive.team_prefect.apartments_stats
GROUP BY month, city
ORDER BY month, city
SQLEOF

cat >"$OUT_DIR/.gitignore" <<'GIEOF'
results/
*.env
*.bak.*
GIEOF

cat >"$OUT_DIR/README.md" <<'READMEEOF'
# Часть 1 — Подключение источников данных через Trino

Один скрипт `person1_trino.sh` выполняет всю часть: проверяет/ставит Trino, проверяет каталоги Hive (и Cloudberry,
если заданы доступы), читает все таблицы, прогоняет SQL для Dashboard и пишет отчёт.

## Быстрый старт
```bash
bash person1_trino.sh                        # полный прогон (идемпотентно)
cat results/latest/report.md                 # итог проверок
ls  results/latest/                          # inventory_*.md, CSV датасетов, run.log
```

## Окружение
| Что | Значение |
|---|---|
| VM | team-26-en, 10.26.0.10, Ubuntu 24.04 |
| Trino | 484, systemd `trino`, `http://127.0.0.1:8080` (HTTP, без auth/TLS), Java 25 |
| Конфиг Trino | `/opt/trino/etc` (-> `/opt/trino-server-484/etc`), каталоги `/opt/trino/etc/catalog` |
| CLI | `~/trino-cli-484` |
| Hive Metastore | `thrift://127.0.0.1:9083`, БД метаданных — PostgreSQL 16 (`hive_metastore`, локально 127.0.0.1:5432) |
| HDFS | `hdfs://team-26-nn:9000`; YARN ResourceManager — `team-26-nn:8032` (3 ноды) |
| HiveServer2 | `jdbc:hive2://10.26.0.10:10000/default` |
| Prefect | systemd `prefect-server-team`, `prefect-flow-team` (ETL → `team_prefect.apartments_stats`) |
| Схемы Hive | `default`, `team_prefect`, `team_prefect_test`, `hw3_part2`, `hw4` |

Цепочка: `Trino :8080 → Hive Connector → Metastore :9083 (PostgreSQL) → HDFS hdfs://team-26-nn:9000`.

## Таблица для Dashboard: `hive.team_prefect.apartments_stats`
`city, rooms, deals, avg_price, avg_price_per_m2, min_price, max_price` + партиция `month` (`YYYY-MM`).

## Cloudberry
На этой VM Cloudberry не обнаружен (локальный PostgreSQL :5432 — это только БД Hive Metastore). Если у команды есть
доступ к Cloudberry (хост/БД/логин из задания), запустить:
```bash
CB_HOST=<host> CB_PORT=5432 CB_DB=<db> CB_USER=<user> CB_PASSWORD='<pass>' bash person1_trino.sh
```
Скрипт проверит соединение через `psql`, создаст `/opt/trino/etc/catalog/cloudberry.properties` (права 640, root:team,
вне Git), перезапустит Trino и прочитает таблицы. Cloudberry PostgreSQL-совместим, отдельного коннектора у Trino нет.

## Подключение Superset (человек 3)
SQLAlchemy URI: `trino://team@127.0.0.1:8080/hive/team_prefect` (если Superset на другой VM — `10.26.0.10:8080`).
Драйвер: `pip install "trino[sqlalchemy]"`. Datasets: каждый файл `sql/datasets/*.sql` = один запрос без `;`.

| Файл | График |
|---|---|
| 00_raw | сырые данные для фильтров (city, rooms, month) |
| 01_kpi_overview | KPI: записи, города, месяцы, сделки, цена, цена/м² |
| 02_deals_share_by_city | Pie/Bar: доля сделок по городам |
| 03_price_by_city | Bar: цена по городам |
| 04_price_per_m2_by_city | Bar: цена за м² |
| 05_price_by_rooms | Grouped bar/Heatmap: цена по комнатам |
| 06_deals_by_month | Line: динамика сделок + прирост |
| 07_min_max_price_by_month | Line: мин/макс цена по месяцам |
| 08_price_trend_by_city_month | Line: тренд цены по городам |
| 09_deals_by_city_month | Heatmap/Stacked bar: сделки город×месяц |

Цены считаются **взвешенно по `deals`**: простое `AVG(avg_price)` — среднее средних и искажает картину
(оно оставлено в 03 как `simple_avg_price` для сравнения). Для временной оси есть `month_start` (date).

## Безопасность
Порт 8080 слушает `0.0.0.0` без аутентификации и TLS — держать только во внутренней сети. Секреты не коммитить
(`results/`, `*.env` в `.gitignore`).

## Флаги скрипта
`SKIP_INSTALL=1`, `SKIP_BEELINE=1`, `SKIP_INVENTORY=1`, `FORCE_HIVE_CATALOG=1`, `MAX_TABLES=40`, `CB_*`.

## Интеграция в общий deploy.sh
```bash
bash scripts/person1_trino.sh || { echo "Trino: есть FAIL, см. results/latest/report.md"; exit 1; }
```
READMEEOF

# копия скрипта в репозиторий
if [ "$(readlink -f "$0" 2>/dev/null)" != "$(readlink -f "$OUT_DIR/scripts/person1_trino.sh")" ]; then
  cp -f "$0" "$OUT_DIR/scripts/person1_trino.sh" 2>/dev/null && chmod +x "$OUT_DIR/scripts/person1_trino.sh"
fi
ok "Сгенерированы sql/, README.md, scripts/ в $OUT_DIR"

# =============================================================================
install_trino() {
  step "1b. Установка Trino ${TRINO_VERSION} (первичная)"
  [ -r "$HADOOP_CONF/core-site.xml" ] && [ -r "$HADOOP_CONF/hdfs-site.xml" ] || die "Нет конфигов Hadoop в $HADOOP_CONF"
  systemctl is-active --quiet hive-metastore || die "Hive Metastore не активен"
  tcp 127.0.0.1 9083 || die "Порт 9083 недоступен"
  tcp "$NN_HOST" 9000 || die "NameNode $NN_HOST:9000 недоступен"
  if sudo ss -lnt | grep -qE ':8080[[:space:]]'; then die "Порт 8080 занят другим процессом"; fi
  if [ -e "$TRINO_HOME" ] && [ ! -L "$TRINO_HOME" ]; then die "$TRINO_HOME существует и не симлинк"; fi

  sudo apt-get update -qq && sudo apt-get install -y openjdk-25-jre-headless curl ca-certificates || die "Не установилась Java 25"
  "$JAVA25/bin/java" -version 2>&1 | head -n1 | grep -q '"25' || die "Ожидалась Java 25"

  local tmp; tmp="$(mktemp -d)"
  if [ ! -x "$TRINO_DIR/bin/launcher" ]; then
    curl --fail --location --retry 3 \
      "https://repo.maven.apache.org/maven2/io/trino/trino-server/${TRINO_VERSION}/trino-server-${TRINO_VERSION}.tar.gz" \
      --output "$tmp/trino-server.tar.gz" || die "Не скачался trino-server"
    tar -tzf "$tmp/trino-server.tar.gz" >/dev/null || die "Повреждён архив trino-server"
    sudo tar -xzf "$tmp/trino-server.tar.gz" -C /opt && sudo chown -R root:root "$TRINO_DIR"
  fi
  rm -rf "$tmp"
  [ -x "$TRINO_DIR/bin/launcher" ] || die "Нет launcher после распаковки"
  sudo ln -sfn "$TRINO_DIR" "$TRINO_HOME"

  sudo install -d -o team -g team -m 0755 "$TRINO_DATA" "$TRINO_LOG"
  sudo install -d -o root -g root -m 0755 "$TRINO_ETC" "$TRINO_ETC/catalog"
  local node_id; node_id="$(cat /proc/sys/kernel/random/uuid)"
  sudo tee "$TRINO_ETC/node.properties" >/dev/null <<EOF
node.environment=production
node.id=${node_id}
node.data-dir=${TRINO_DATA}/data
EOF
  sudo tee "$TRINO_ETC/jvm.config" >/dev/null <<'EOF'
-server
-Xmx1024M
-XX:ReservedCodeCacheSize=128M
-XX:+ExitOnOutOfMemoryError
-XX:+HeapDumpOnOutOfMemoryError
-XX:+ExplicitGCInvokesConcurrent
-Djdk.attach.allowAttachSelf=true
-Djdk.nio.maxCachedBufferSize=2000000
EOF
  sudo tee "$TRINO_ETC/config.properties" >/dev/null <<EOF
coordinator=true
node-scheduler.include-coordinator=true
http-server.http.port=${TRINO_PORT}
discovery.uri=http://127.0.0.1:${TRINO_PORT}
query.max-memory-per-node=512MB
query.max-memory=512MB
query.max-total-memory=768MB
memory.heap-headroom-per-node=256MB
EOF
  write_hive_catalog "$TRINO_ETC/catalog/hive.properties"

  local req=""
  systemctl cat hive-metastore >/dev/null 2>&1 && req="Requires=hive-metastore.service"
  sudo tee /etc/systemd/system/trino.service >/dev/null <<EOF
[Unit]
Description=Trino SQL Query Engine
After=network-online.target hive-metastore.service
Wants=network-online.target
${req}

[Service]
Type=simple
User=team
Group=team
WorkingDirectory=${TRINO_HOME}
Environment="JAVA_HOME=${JAVA25}"
Environment="PATH=${JAVA25}/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin"
ExecStart=${TRINO_HOME}/bin/launcher run
Restart=on-failure
RestartSec=10
TimeoutStartSec=180
TimeoutStopSec=120
LimitNOFILE=65536
UMask=0027

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload && sudo systemctl enable trino.service && sudo systemctl start trino.service
  ok "Trino ${TRINO_VERSION} установлен и запущен"
}

hive_catalog_content() {
  cat <<EOF
connector.name=hive
hive.metastore.uri=${HMS_URI}
fs.hadoop.enabled=true
hive.config.resources=${HADOOP_CONF}/core-site.xml,${HADOOP_CONF}/hdfs-site.xml
EOF
}
write_hive_catalog() {
  hive_catalog_content | sudo tee "$1" >/dev/null && sudo chmod 0644 "$1"
}

# =============================================================================
step "1. Trino: наличие и запуск"
if [ -x "$TRINO_DIR/bin/launcher" ] && [ -f /etc/systemd/system/trino.service ]; then
  ok "Trino ${TRINO_VERSION} уже установлен (переустановка не выполняется)"
  if ! systemctl is-active --quiet trino; then
    warn "Служба trino не активна — запускаю"
    sudo systemctl start trino
  fi
elif [ "${SKIP_INSTALL:-0}" = 1 ]; then
  die "Trino не установлен, а SKIP_INSTALL=1"
else
  install_trino
fi
systemctl is-active --quiet trino && ok "systemd: trino active" || die "Служба trino не запустилась"
systemctl is-enabled --quiet trino && ok "systemd: trino в автозагрузке" || warn "trino не в автозагрузке"

# =============================================================================
step "2. Trino CLI"
if [ ! -s "$TRINO_CLI" ]; then
  info "CLI не найден, скачиваю"
  curl -fL --retry 3 "https://github.com/trinodb/trino/releases/download/${TRINO_VERSION}/trino-cli-${TRINO_VERSION}" -o "$TRINO_CLI" \
   || curl -fL --retry 3 "https://repo.maven.apache.org/maven2/io/trino/trino-cli/${TRINO_VERSION}/trino-cli-${TRINO_VERSION}-executable.jar" -o "$TRINO_CLI" \
   || { rm -f "$TRINO_CLI"; die "Не удалось скачать Trino CLI"; }
  chmod +x "$TRINO_CLI"
fi
chmod +x "$TRINO_CLI" 2>/dev/null
ver="$(JAVA_HOME="$JAVA25" PATH="$JAVA25/bin:$PATH" "$TRINO_CLI" --version 2>&1 | head -n1)"
[[ "$ver" == *"$TRINO_VERSION"* ]] && ok "CLI: $ver" || die "CLI не запускается: $ver"

# =============================================================================
step "3. Каталог hive"
HIVE_PROP="$TRINO_ETC/catalog/hive.properties"
if [ ! -f "$HIVE_PROP" ]; then
  write_hive_catalog "$HIVE_PROP"; NEED_RESTART=1; ok "hive.properties создан"
elif diff -q <(sudo cat "$HIVE_PROP") <(hive_catalog_content) >/dev/null; then
  ok "hive.properties соответствует эталону"
elif [ "${FORCE_HIVE_CATALOG:-0}" = 1 ]; then
  sudo cp -a "$HIVE_PROP" "$HIVE_PROP.bak.$TS"; write_hive_catalog "$HIVE_PROP"; NEED_RESTART=1
  ok "hive.properties перезаписан (backup: $HIVE_PROP.bak.$TS)"
else
  warn "hive.properties отличается от эталона — НЕ трогаю (FORCE_HIVE_CATALOG=1 для замены)"
fi

# =============================================================================
step "4. Дополнительные источники (Cloudberry / PostgreSQL)"
info "Поиск PostgreSQL-совместимых серверов в кластере (порты 5432/5433/7000):"
cand_hosts="$( { awk '!/^#/ && /team-26|10\.26\./ {for(i=2;i<=NF;i++) print $i}' /etc/hosts; echo team-26-nn; echo team-26-00; echo team-26-01; } | sort -u )"
found_pg=0
for h in $cand_hosts; do
  for p in 5432 5433 7000; do
    if tcp "$h" "$p"; then info "  открыт: $h:$p"; found_pg=1; fi
  done
done
[ "$found_pg" = 1 ] || info "  других открытых портов БД не найдено"

if [ -n "${CB_HOST:-}" ] && [ -n "${CB_DB:-}" ] && [ -n "${CB_USER:-}" ] && [ -n "${CB_PASSWORD:-}" ]; then
  if ! command -v psql >/dev/null; then
    warn "psql не установлен — проверка соединения с Cloudberry пропущена"
  fi
  if PGPASSWORD="$CB_PASSWORD" PGCONNECT_TIMEOUT=10 timeout 20 psql -h "$CB_HOST" -p "$CB_PORT" -U "$CB_USER" -d "$CB_DB" -Atc 'select 1' >/dev/null 2>&1; then
    ok "Cloudberry/PostgreSQL ${CB_HOST}:${CB_PORT}/${CB_DB} доступен (psql)"
    CB_PROP="$TRINO_ETC/catalog/${CB_CATALOG}.properties"
    cb_new="$(mktemp)"
    cat >"$cb_new" <<EOF
connector.name=postgresql
connection-url=jdbc:postgresql://${CB_HOST}:${CB_PORT}/${CB_DB}
connection-user=${CB_USER}
connection-password=${CB_PASSWORD}
EOF
    if [ -f "$CB_PROP" ] && diff -q <(sudo cat "$CB_PROP") "$cb_new" >/dev/null; then
      ok "Каталог ${CB_CATALOG} уже настроен"
    else
      sudo install -m 0640 -o root -g team "$cb_new" "$CB_PROP" && NEED_RESTART=1 && ok "Каталог ${CB_CATALOG} записан в $CB_PROP (640 root:team)"
    fi
    rm -f "$cb_new"
  else
    fail "Cloudberry ${CB_HOST}:${CB_PORT}/${CB_DB}: соединение/авторизация не удались — каталог не создан"
  fi
else
  warn "Cloudberry не настроен: нет CB_HOST/CB_DB/CB_USER/CB_PASSWORD (на этой VM его нет — см. README)"
fi

if [ "$NEED_RESTART" = 1 ]; then
  info "Каталоги изменены — перезапуск Trino"
  sudo systemctl restart trino
fi
wait_trino && ok "Trino принимает SQL ($TRINO_URL)" || die "Trino не отвечает на SQL"
nodes="$(tsql "SELECT count(*) FROM system.runtime.nodes WHERE state='active'")"
[ "$nodes" = "1" ] && ok "Активных узлов Trino: 1 (coordinator)" || warn "Узлов Trino: $nodes"

# =============================================================================
step "5. Инфраструктура"
# --- HDFS
if tcp "$NN_HOST" 9000; then ok "HDFS NameNode $NN_HOST:9000 доступен"; else fail "HDFS NameNode $NN_HOST:9000 недоступен"; fi
parts="$(timeout 60 /opt/hadoop/bin/hdfs dfs -ls /user/team/team_prefect/apartments_stats 2>/dev/null | grep -c 'month=')"
[ "${parts:-0}" -gt 0 ] && ok "HDFS: партиций apartments_stats в файловой системе: $parts" || fail "HDFS: партиции apartments_stats не найдены"
# --- YARN (ResourceManager на NameNode-хосте)
if tcp "$NN_HOST" 8032; then
  nn="$(timeout 60 /opt/hadoop/bin/yarn node -list 2>/dev/null | grep -c RUNNING)"
  [ "${nn:-0}" -gt 0 ] && ok "YARN: ResourceManager $NN_HOST:8032, нод RUNNING: $nn" || warn "YARN: RM доступен, но RUNNING-нод нет"
else
  warn "YARN ResourceManager $NN_HOST:8032 недоступен"
fi
# --- Hive Metastore + его БД
systemctl is-active --quiet hive-metastore && ok "systemd: hive-metastore active" || warn "hive-metastore не active по systemd"
tcp 127.0.0.1 9083 && ok "Hive Metastore :9083 слушает" || fail "Hive Metastore :9083 недоступен"
hms_url="$(sudo -n grep -A1 'javax.jdo.option.ConnectionURL' "$HIVE_CONF/hive-site.xml" 2>/dev/null | grep -o '<value>[^<]*</value>' | sed 's/<[^>]*>//g' | head -n1)"
if [ -n "$hms_url" ]; then
  masked="$(printf '%s' "$hms_url" | sed -E 's/(password=)[^&;]*/\1***/Ig')"
  if [[ "$hms_url" == *postgresql* ]]; then ok "Metastore использует PostgreSQL: $masked"
  elif [[ "$hms_url" == *derby* ]]; then warn "Metastore использует embedded Derby: $masked"
  else warn "Metastore БД: $masked"; fi
  hms_db="${hms_url##*/}"; hms_db="${hms_db%%\?*}"
  if [[ "$hms_url" == *postgresql* ]]; then
    ntbl="$(cd /tmp && sudo -n -u postgres psql -d "$hms_db" -Atc 'SELECT count(*) FROM "TBLS"' 2>/dev/null)"
    if [[ "$ntbl" =~ ^[0-9]+$ ]]; then
      ok "PostgreSQL БД $hms_db: таблиц в метаданных Hive: $ntbl"
      mdbs="$(cd /tmp && sudo -n -u postgres psql -d "$hms_db" -Atc 'SELECT "NAME" FROM "DBS"' 2>/dev/null)"
      tdbs="$(tsql 'SHOW SCHEMAS FROM hive')"
      missing=""
      while IFS= read -r d; do [ -n "$d" ] && ! grep -qx "$d" <<<"$tdbs" && missing="$missing $d"; done <<<"$mdbs"
      [ -z "$missing" ] && ok "Trino видит все БД Metastore: $(tr '\n' ' ' <<<"$mdbs")" || warn "Trino не видит БД Metastore:$missing"
    else
      warn "Не удалось прочитать метаданные из PostgreSQL ($hms_db)"
    fi
  fi
else
  warn "Не удалось прочитать $HIVE_CONF/hive-site.xml (нужен sudo)"
fi
# --- HiveServer2
if tcp 10.26.0.10 10000; then
  ok "HiveServer2 10.26.0.10:10000 слушает"
  if [ "${SKIP_BEELINE:-0}" != 1 ]; then
    bl="$(timeout 90 /opt/hive/bin/beeline -u 'jdbc:hive2://10.26.0.10:10000/default' -n team --silent=true --outputformat=csv2 -e 'SHOW TABLES IN team_prefect' 2>/dev/null </dev/null)"
    grep -q apartments_stats <<<"$bl" && ok "Beeline→HiveServer2: видит team_prefect.apartments_stats (тот же результат, что в Trino)" || warn "Beeline не показал apartments_stats"
  fi
else
  warn "HiveServer2 :10000 недоступен"
fi
# --- Prefect
for u in prefect-server-team prefect-flow-team; do
  systemctl is-active --quiet "$u" && ok "systemd: $u active" || warn "$u не active"
done
curl -fs --max-time 5 http://127.0.0.1:4200/api/health >/dev/null && ok "Prefect API :4200 healthy" || warn "Prefect API :4200 не отвечает"
# --- Spark
[ -x /opt/spark/bin/spark-submit ] && ok "Spark: $(/opt/spark/bin/spark-submit --version 2>&1 | grep -m1 -o 'version [0-9.]*')" || warn "Spark не найден в /opt/spark"
# --- Superset (информативно, зона человека 3)
if pgrep -af superset >/dev/null 2>&1; then info "Superset запущен на этой VM"; else info "Superset на этой VM не обнаружен (зона человека 3)"; fi
# --- Безопасность
sudo -n ufw status 2>/dev/null | head -n1 | sed 's/^/  [INFO] ufw: /'
ss -ltn | grep -q '0.0.0.0:8080\|\*:8080' && warn "Trino :8080 слушает на всех интерфейсах без auth/TLS (допустимо только во внутренней сети)"

# =============================================================================
step "6. Инвентаризация каталогов Trino"
if [ "${SKIP_INVENTORY:-0}" = 1 ]; then
  info "пропущено (SKIP_INVENTORY=1)"
else
  inventory_catalog() {
    local cat="$1" f="$RES_DIR/inventory_$1.md" schemas s tables t cnt n=0
    { echo "# Каталог \`$cat\` — $(date '+%F %T')"; echo; } >"$f"
    if ! schemas="$(tsql "SHOW SCHEMAS FROM $cat")"; then fail "$cat: SHOW SCHEMAS: $(short <<<"$schemas")"; return 1; fi
    ok "$cat: схемы: $(grep -v '^information_schema$' <<<"$schemas" | tr '\n' ' ')"
    while IFS= read -r s; do
      [ -z "$s" ] && continue
      case "$s" in information_schema|pg_catalog|pg_toast|pg_aoseg|pg_bitmapindex|gp_toolkit|gp_*) continue;; esac
      if ! tables="$(tsql "SHOW TABLES FROM $cat.\"$s\"")"; then warn "$cat.$s: SHOW TABLES: $(short <<<"$tables")"; continue; fi
      echo "## $cat.$s" >>"$f"
      if [ -z "$tables" ]; then echo "(нет таблиц)" >>"$f"; info "$cat.$s: таблиц нет"; continue; fi
      while IFS= read -r t; do
        [ -z "$t" ] && continue
        n=$((n+1))
        if [ "$n" -gt "$MAX_TABLES" ]; then warn "$cat: достигнут лимит MAX_TABLES=$MAX_TABLES"; break 2; fi
        cnt="$(tsql "SELECT count(*) FROM $cat.\"$s\".\"$t\"")"
        if [[ "$cnt" =~ ^[0-9]+$ ]]; then
          ok "$cat.$s.$t: читается, строк: $cnt"
          echo "### $s.$t — строк: $cnt" >>"$f"
        else
          warn "$cat.$s.$t: не читается через Trino: $(short <<<"$cnt")"
          echo "### $s.$t — НЕ ЧИТАЕТСЯ" >>"$f"
        fi
        tsql "SHOW COLUMNS FROM $cat.\"$s\".\"$t\"" | cut -d, -f1,2 | sed 's/,/ : /; s/^/- /' >>"$f"
        echo >>"$f"
      done <<<"$tables"
    done <<<"$schemas"
  }
  while IFS= read -r c; do
    [ "$c" = "system" ] || [ -z "$c" ] || [ "$c" = "jmx" ] || [ "$c" = "memory" ] || [ "$c" = "tpch" ] || [ "$c" = "tpcds" ] || inventory_catalog "$c"
  done <<<"$(tsql 'SHOW CATALOGS')"
  info "Подробности: $RES_DIR/inventory_*.md"
fi

# =============================================================================
step "7. Качество данных: hive.team_prefect.apartments_stats"
T="hive.team_prefect.apartments_stats"
cnt="$(tsql "SELECT count(*) FROM $T")"
if [[ "$cnt" =~ ^[0-9]+$ ]] && [ "$cnt" -gt 0 ]; then ok "apartments_stats: $cnt строк (Trino → Metastore → HDFS)"; else die "apartments_stats не читается: $(short <<<"$cnt")"; fi
np="$(tsql "SELECT count(*) FROM hive.team_prefect.\"apartments_stats\$partitions\"")"
if [[ "$np" =~ ^[0-9]+$ ]]; then
  [ "$np" = "${parts:-x}" ] && ok "Партиции: Trino=$np, HDFS=$parts (совпадают)" || warn "Партиции: Trino=$np, HDFS=${parts:-?}"
fi
nulls="$(tsql "SELECT count_if(city IS NULL OR rooms IS NULL OR deals IS NULL OR avg_price IS NULL OR avg_price_per_m2 IS NULL OR month IS NULL) FROM $T")"
[ "$nulls" = "0" ] && ok "NULL в ключевых колонках: 0" || warn "NULL в ключевых колонках: $nulls"
neg="$(tsql "SELECT count_if(deals < 0 OR avg_price <= 0 OR min_price > max_price) FROM $T")"
[ "$neg" = "0" ] && ok "Логическая согласованность (deals>=0, цены>0, min<=max): ок" || warn "Аномальных строк: $neg"
dups="$(tsql "SELECT count(*) FROM (SELECT city, rooms, month FROM $T GROUP BY 1,2,3 HAVING count(*) > 1)")"
[ "$dups" = "0" ] && ok "Дублей по (city, rooms, month): 0" || warn "Дублей по (city, rooms, month): $dups"
a="$(tsql "SELECT SUM(deals) FROM $T")"
b="$(tsql "SELECT SUM(d) FROM (SELECT month, SUM(deals) AS d FROM $T GROUP BY month)")"
[ -n "$a" ] && [ "$a" = "$b" ] && ok "Кросс-проверка: сумма сделок = сумма по месяцам ($a)" || warn "Кросс-проверка сделок не сошлась: $a vs $b"

# =============================================================================
step "8. SQL-датасеты для Dashboard"
for f in "$SQL_DIR"/datasets/*.sql; do
  name="$(basename "$f" .sql)"; out="$RES_DIR/${name}.csv"
  if res="$(tsql "$(cat "$f")" CSV_HEADER_UNQUOTED)"; then
    printf '%s\n' "$res" >"$out"
    rows=$(( $(wc -l <"$out") - 1 ))
    if [ "$rows" -gt 0 ]; then ok "dataset $name: $rows строк -> $(basename "$out")"; else warn "dataset $name: 0 строк"; fi
    head -n 4 "$out" | cut -c1-140 | sed 's/^/        /'
  else
    fail "dataset $name: ошибка: $(short <<<"$res")"
  fi
done
# проверка файла с несколькими запросами
if tsql "$(cat "$SQL_DIR/check_connections.sql")" ALIGNED >"$RES_DIR/check_connections.txt"; then
  ok "sql/check_connections.sql выполнен"
else
  warn "sql/check_connections.sql: ошибки, см. check_connections.txt"
fi

# =============================================================================
finish
[ "$FAILN" -eq 0 ]
