# Источники данных через Trino (часть 1)

Единая точка SQL-доступа к данным проекта. Всё, что нужно для Dashboard, читается через Trino.
Состояние на 13.12.2026: проверка `person1_trino.sh` — OK=45, WARN=3, FAIL=0.

## Подключение

| Параметр | Значение |
|---|---|
| Сервер | `team-26-en`, `10.26.0.10` |
| Trino | 484, HTTP, порт `8080`, без аутентификации и TLS |
| Пользователь | `team` (пароль не нужен) |
| Каталог / схема по умолчанию | `hive` / `team_prefect` |
| **SQLAlchemy URI для Superset** | `trino://team@127.0.0.1:8080/hive/team_prefect` |

Если Superset стоит на другой VM, замените `127.0.0.1` на `10.26.0.10`.
Драйвер для Superset: `pip install "trino[sqlalchemy]"`.

Проверка из консоли:

```bash
~/trino-cli-484 --server http://127.0.0.1:8080 --user team \
  --execute "SELECT count(*) FROM hive.team_prefect.apartments_stats"   # ожидается 180
```

## Какие данные доступны

Единственный источник — каталог `hive` (Hive Metastore на PostgreSQL → файлы в HDFS). Cloudberry в инфраструктуре не обнаружен.

| Таблица | Строк | Статус |
|---|---|---|
| `hive.team_prefect.apartments_stats` | 180 | **основная, использовать для Dashboard** |
| `hive.hw4.apartments_stats` | 180 | копия тех же данных с семинара HW4 |
| `hive.hw3_part2.apartments` | 5 | небольшая таблица с HW3 |
| `hive.team_prefect_test.apartments_stats` | — | **не читается** (в HDFS нет данных партиций), не использовать |

### Структура `apartments_stats`

| Колонка | Тип | Описание |
|---|---|---|
| `city` | string | город: Moscow, Saint Petersburg, Kazan, Novosibirsk, Yekaterinburg |
| `rooms` | int | количество комнат |
| `deals` | bigint | количество сделок |
| `avg_price` | bigint | средняя цена |
| `avg_price_per_m2` | double | средняя цена за м² |
| `min_price` / `max_price` | bigint | минимальная / максимальная цена |
| `month` | string | месяц `YYYY-MM`, партиция, 9 значений: 2026-01 … 2026-09 |

Всего 180 строк = 5 городов × 4 типа комнат × 9 месяцев, 4940 сделок. Данные учебные: последний месяц — 2026-09.

## SQL для визуализаций

Каждый файл в `sql/datasets/` — один запрос без `;`, его можно вставить как Dataset в Superset (SQL Lab → Save as dataset).

| Файл | Что даёт | Тип графика |
|---|---|---|
| `00_raw.sql` | сырые строки + `month_start` (date) | фильтры, таблица |
| `01_kpi_overview.sql` | записи, города, месяцы, сделки, средняя цена, цена/м² | Big Number |
| `02_deals_share_by_city.sql` | сделки и доля по городам | Pie / Bar |
| `03_price_by_city.sql` | цена по городам (взвешенная и простая), min/max | Bar |
| `04_price_per_m2_by_city.sql` | цена за м² по городам | Bar |
| `05_price_by_rooms.sql` | цена и сделки по городу и комнатам | Grouped bar / Heatmap |
| `06_deals_by_month.sql` | сделки по месяцам и прирост к предыдущему | Line / Bar |
| `07_min_max_price_by_month.sql` | min/max цена по месяцам | Line |
| `08_price_trend_by_city_month.sql` | тренд цены по городам | Line (серия = city) |
| `09_deals_by_city_month.sql` | сделки город × месяц | Heatmap / Stacked bar |

Для временной оси используйте `month_start` (тип date), а не строку `month`.

### Важно про цены

Простое `AVG(avg_price)` — это среднее средних значений по строкам, оно не учитывает число сделок и искажает картину.
Во всех датасетах основной показатель — **взвешенный по `deals`**: `SUM(avg_price * deals) / SUM(deals)`.
Простое среднее оставлено только в `03_price_by_city` (`simple_avg_price`) для сравнения. Если пишете свои запросы, считайте так же.

### Заметки для SQL в Trino

- Партиционная колонка `month` в запросах с фильтром `WHERE month = '2026-05'` читает только нужную партицию.
- Список партиций: `SELECT * FROM hive.team_prefect."apartments_stats$partitions"`.
- Не используйте `SELECT *` по большим выборкам: у Trino ограничение памяти 512 МБ на запрос (VM 3.8 ГБ).

## Как проверить и обновить

Одна команда выполняет все проверки подключения, читает все таблицы Hive и прогоняет все датасеты:

```bash
bash person1_trino.sh
cat ~/hse_data_platforms_team26/person1_trino/results/latest/report.md
```

Результаты (CSV каждого датасета, описание таблиц `inventory_hive.md`, лог) лежат в `results/latest/`.
Скрипт идемпотентен: если Trino уже установлен, он ничего не переустанавливает и не перезаписывает рабочие конфиги.
Код возврата `1` означает, что есть хотя бы один FAIL. Полезные флаги: `SKIP_BEELINE=1`, `SKIP_INVENTORY=1`, `OUT_DIR=<путь>`.

## Как устроено

```
Superset / SQL-клиент ──► Trino :8080 ──► Hive Connector ──► Hive Metastore :9083 (PostgreSQL, БД hive_metastore)
                                                   └────────► HDFS hdfs://team-26-nn:9000 (файлы таблиц)
```

Данные в `team_prefect.apartments_stats` обновляет ETL на Prefect (`prefect-flow-team`, Spark → HDFS). Trino только читает.

| Сервис | Адрес | Состояние |
|---|---|---|
| HDFS NameNode | `team-26-nn:9000` | работает |
| YARN ResourceManager | `team-26-nn:8032`, 3 ноды RUNNING | работает |
| Hive Metastore | `127.0.0.1:9083` | работает |
| HiveServer2 | `10.26.0.10:10000` | работает |
| Prefect API | `127.0.0.1:4200` | работает |
| Spark | 3.5.7, `/opt/spark` | установлен |

## Ограничения и безопасность

- Порт 8080 слушает на всех интерфейсах без аутентификации и TLS, файрвол выключен. Использовать только во внутренней сети.
- Trino работает на VM с 3.8 ГБ памяти и 2 CPU вместе с Hive, Prefect и Spark: тяжёлые одновременные запросы могут замедлить остальное.
- Пароли и секреты в репозиторий не коммитить (`results/` и `*.env` исключены через `.gitignore`).
