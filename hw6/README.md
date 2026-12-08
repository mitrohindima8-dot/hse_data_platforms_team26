# ДЗ 6. Загрузка данных в Apache Cloudberry через gpfdist

Загружаем `taxi_small.csv` (NYC taxi, 100 000 строк) в Cloudberry 2.2.0 через gpfdist и внешнюю таблицу, переносим во внутреннюю распределенную таблицу, проверяем сегменты, делаем аналитику и витрину по дням.

Кластер: координатор `team-05-nn` + 2 сегмента (`team-05-00`, `team-05-01`). gpfdist работает на `team-05-en:8081` и отдает каталог `/srv/gpfdist`.

## Подключение

```bash
ssh team26@171.22.73.82
source /usr/cloudberry-db/cloudberry-env.sh
psql -h team-05-nn -U team26 -d idp
```

БД `idp`, пользователь `team26`, схема `team26`.

## Скрипты

| Файл | Что делает |
|------|------------|
| `deploy.sh` | запускает все шаги по порядку |
| `check.sql` | пользователь, база, схема, права на схему team26 |
| `prepare.sh` | копирует `taxi_small.csv` в `/srv/gpfdist/team26/`, сверяет с оригиналом, проверяет заголовок и считает строки |
| `create_external.sql` | внешняя таблица `team26.team26_ext` через gpfdist |
| `verify_external.sql` | count(*) внешней таблицы = число строк CSV |
| `load_taxi.sql` | внутренняя таблица `team26.team26_taxi` (DISTRIBUTED BY pickup_at), перенос данных из внешней |
| `verify_taxi.sql` | count(*) = число строк CSV, строки по сегментам 0 и 1, перекос не больше 2x |
| `analytics.sql` | 3 аналитических запроса, два с JOIN к `public.taxi_zones` |
| `daily.sql` | витрина `team26.team26_daily` через CREATE TABLE AS SELECT ... GROUP BY, ANALYZE таблиц |
| `cleanup.sql` | DROP EXTERNAL TABLE team26_ext, список оставшихся таблиц и их размер |

## Запуск

На сервере от team26:

```bash
git clone -b HW-6 https://github.com/mitrohindima8-dot/hse_data_platforms_team26.git
bash hse_data_platforms_team26/hw6/deploy.sh
```

Шаги `deploy.sh`:

1. проверка подключения (`check.sql`)
2. проверка gpfdist на порту 8081
3. копирование CSV в `/srv/gpfdist/team26/` и подсчет строк (`prepare.sh`)
4. внешняя таблица и проверка чтения (`create_external.sql`, `verify_external.sql`)
5. внутренняя таблица, перенос данных, проверка сегментов (`load_taxi.sql`, `verify_taxi.sql`)
6. аналитические запросы (`analytics.sql`)
7. витрина по дням и ANALYZE (`daily.sql`)
8. удаление внешней таблицы и CSV (`cleanup.sql`, `rm`)

Скрипт можно запускать повторно: CSV копируется заново, внешняя таблица пересоздается, внутренняя очищается через TRUNCATE и загружается заново, витрина пересоздается.

## Ключ распределения

`team26_taxi` распределена по `pickup_at` (время посадки).

- у `pickup_at` очень много разных значений (почти уникальное время с точностью до секунды), поэтому хэш раскладывает строки по сегментам почти поровну: 50 357 и 49 643
- другие варианты хуже: `vendor_id` всего 2 значения, `pickup_day` фактически 2 дня (70% строк в одном), `pickup_zone_id` 226 значений, но с сильным перекосом (85% поездок из Манхэттена, 8% только из JFK)
- минус: JOIN с `taxi_zones` идет не локально на сегменте. Но справочник маленький (265 строк), его дешево разослать на оба сегмента

Витрина `team26_daily` распределена `RANDOMLY`: в ней 3 строки, по `pickup_day` все легли бы криво.

## Результаты самопроверки

**Строки**

| Где | Строк |
|-----|-------|
| `taxi_small.csv` | 100 000 |
| `team26_ext` (через gpfdist) | 100 000 |
| `team26_taxi` | 100 000 |

**Распределение по сегментам**

| gp_segment_id | Строк |
|---------------|-------|
| 0 | 50 357 |
| 1 | 49 643 |

Оба сегмента есть, перекос 1,4% (до 2x допустимо).

**Запрос 1. Поездки по поставщикам**

| vendor_id | trips | revenue_usd | avg_distance |
|-----------|-------|-------------|--------------|
| 2 | 77 128 | 2 354 513.50 | 4.29 |
| 1 | 22 872 | 649 866.92 | 3.90 |

**Запрос 2. Топ-10 зон посадки (JOIN с taxi_zones)**

| borough | zone | trips | revenue_usd | avg_distance |
|---------|------|-------|-------------|--------------|
| Queens | JFK Airport | 8 035 | 620 416.07 | 15.64 |
| Manhattan | Penn Station/Madison Sq West | 4 302 | 102 142.93 | 2.60 |
| Manhattan | Midtown Center | 4 073 | 103 208.12 | 3.11 |
| Queens | LaGuardia Airport | 3 879 | 238 102.51 | 9.46 |
| Manhattan | Upper East Side South | 3 360 | 63 214.83 | 2.16 |
| Manhattan | Midtown East | 3 345 | 79 597.89 | 2.74 |
| Manhattan | Clinton East | 3 104 | 79 110.28 | 3.15 |
| Manhattan | Upper East Side North | 3 093 | 61 046.86 | 2.11 |
| Manhattan | Times Sq/Theatre District | 3 057 | 99 239.31 | 4.54 |
| Manhattan | Murray Hill | 2 945 | 69 148.65 | 2.68 |

**Запрос 3. Поездки по районам (JOIN с taxi_zones)**

| borough | trips | trips_pct | avg_check_usd |
|---------|-------|-----------|---------------|
| Manhattan | 84 717 | 84.7 | 23.58 |
| Queens | 13 464 | 13.5 | 69.45 |
| Brooklyn | 1 087 | 1.1 | 32.50 |
| Unknown | 390 | 0.4 | 34.06 |
| Bronx | 191 | 0.2 | 42.94 |
| N/A | 118 | 0.1 | 96.37 |
| EWR | 29 | 0.0 | 96.68 |
| Staten Island | 4 | 0.0 | 87.56 |

Выводы: 85% поездок начинаются в Манхэттене, но поездки из Квинса (в основном аэропорты JFK и LaGuardia) дальше и в 3 раза дороже. JFK дает 8% поездок и 21% выручки.

**Витрина team26_daily**

| pickup_day | trips | revenue_usd | avg_distance |
|------------|-------|-------------|--------------|
| 2024-01-01 | 70 495 | 2 142 721.65 | 4.23 |
| 2024-01-02 | 29 491 | 861 406.75 | 4.15 |
| 2024-01-03 | 1 | 18.00 | 1.41 |

В файле есть 13 строк с битыми датами (2002-12-31, 2009-01-01, 2023-12-31), в витрину берем только январь 2024. Выручка включает возвраты (отрицательные `amount_cents`).

**Размер данных**

| Что | Размер |
|-----|--------|
| сырой CSV `taxi_small.csv` | 6,8 МБ |
| `team26_taxi` в БД | 7,6 МБ (7 744 kB) |
| `team26_daily` в БД | 160 kB |
| вся схема team26 | 7,7 МБ (7 904 kB) |

**Уборка**

- `team26_ext` удалена (`DROP EXTERNAL TABLE`), в схеме остались только `team26_taxi` и `team26_daily`
- CSV удален, в `/srv/gpfdist/team26/` 0 файлов
- ANALYZE выполнен для `team26_taxi` и `team26_daily`
