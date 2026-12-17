# ДЗ 7. Дашборд user26

В Apache Superset опубликованы 8 визуализаций по поездкам NYC Taxi из ДЗ 6.
[Скриншот](superset/dashboard.webp) · [Экспорт дашборда](superset/dashboard_export.zip)

## Подключение

```bash
ssh -N -L 18126:127.0.0.1:18126 team26@171.22.73.82
```

Открыть [user26](http://localhost:18126/superset/dashboard/user26/), войти как `team26` и обновить дашборд. Пароль Superset передаётся отдельно. Значения четырёх показателей и четырёх диаграмм приведены ниже.

## Запуск и проверка

Выполнить локально из корня ветки `HW-7`.

```bash
ssh team26@171.22.73.82 'mkdir -p hw7'
scp -r check_dashboard.sh check_queries.sh cb_queries.sql superset team26@171.22.73.82:hw7/
ssh team26@171.22.73.82 'cd hw7 && bash check_queries.sh cb && bash check_dashboard.sh'
```

[check_dashboard.sh](check_dashboard.sh) проверяет Superset, выводит размер CSV, список графиков и [результаты SQL](superset/check_superset.sql). Для подключения к Cloudberry вручную выполнить команды ниже.

```bash
ssh team26@171.22.73.82
source /usr/cloudberry-db/cloudberry-env.sh
psql -h team-05-nn -U team26 -d idp
```

Для создания дашборда на новом экземпляре выполнить [установку Superset и подключение Cloudberry](superset/README_superset.md) из `~/hw7/superset`. Затем запустить скрипт на сервере курса.

```bash
cd ~/hw7/superset
~/superset-hw7/.venv/bin/python create_dashboard.py
```

## Источники

Superset читает Cloudberry напрямую. Датасет `user26_taxi_analysis` соединяет `team26.team26_taxi` с `public.taxi_zones` по `pickup_zone_id = location_id` через `LEFT JOIN`. Из 100 000 поездок 13 выходят за январь 2024 года. После фильтра и соединения осталось 99 987 строк. Возвраты учтены.

Отдельно проверили Hive через Trino. В `hive.team_prefect.apartments_stats` 180 строк, 4 940 сделок, 5 городов и 9 месяцев. С сервера Superset соединение с `10.26.0.10:8080` завершилось по тайм-ауту.

```bash
ssh team@111.88.129.35 'mkdir -p hw7'
scp check_queries.sh hive_queries.sql team@111.88.129.35:hw7/
ssh team@111.88.129.35 'cd hw7 && bash check_queries.sh hive'
```

На узлах team-26 сервис Pimcore не обнаружен. На edge путь `/admin/` вернул HTTP 404, в Trino доступны только каталоги `hive` и `system`. Экспорт из Pimcore не выполняли.

```bash
ssh team@111.88.129.35
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1/admin/
/usr/lib/jvm/java-25-openjdk-amd64/bin/java -jar ~/trino-cli-484 --server http://127.0.0.1:8080 --execute "SHOW CATALOGS"
```

[Подключение Trino и описание запросов](sources.md) · [SQL для Hive](hive_queries.sql) · [SQL для Cloudberry](cb_queries.sql)

## Самопроверка 17.12.2026

При открытии `user26` без сессии Superset перенаправляет на вход. В журнале за 16.12 все 8 запросов графиков вернули HTTP 200.

Hive и Cloudberry прошли по 7 проверок. В витрине `team26_daily` 3 строки, сумма поездок совпала с дашбордом. В справочнике 265 зон, дубликатов ключа нет.

| Показатель | Результат |
|---|---:|
| Поездки | 99 987 |
| Выручка | 3 004 146,40 USD |
| Средний чек | 30,05 USD |
| Средняя дистанция | 4,20 мили |
| Самый загруженный час | 12:00–12:59, 7 708 поездок |
| Район с наибольшим числом посадок | Manhattan, 84 705 |
| Лидер топ-10 зон | JFK Airport, 8 035 |
| Лидер по выручке | Перевозчик № 2, 2 354 279,48 USD |

В ДЗ 6 для `team26_taxi` выбрали `DISTRIBUTED BY (pickup_at)`. У времени посадки 63 586 разных значений, пропусков нет. Хеширование распределило строки почти поровну между сегментами 0 и 1 — 50 357 и 49 643.

[Исходный CSV](superset/raw_sizes.txt) занимает 7 063 247 байт. В Cloudberry таблица поездок занимает 7 552 kB, витрина и справочник — по 160 kB. Всего 7 872 kB.

[Полный вывод SQL](superset/selfcheck.txt)
