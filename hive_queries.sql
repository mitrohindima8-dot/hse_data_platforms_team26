-- запросы для дашборда по квартирам, источник hive через trino
-- таблица hive.team_prefect.apartments_stats (дз 5, prefect + spark)
-- в таблице уже агрегаты по город/комнаты/месяц, поэтому среднюю цену
-- считаю взвешенно по числу сделок, а не avg(avg_price)

-- 1 kpi для big number
SELECT sum(deals) AS deals_total,
       count(DISTINCT city) AS cities,
       count(DISTINCT month) AS months,
       CAST(round(sum(avg_price * deals) / CAST(sum(deals) AS double)) AS bigint) AS avg_price,
       CAST(round(sum(avg_price_per_m2 * deals) / sum(deals)) AS bigint) AS avg_price_m2
FROM hive.team_prefect.apartments_stats;

-- 2 динамика по месяцам (line chart)
SELECT date_parse(month || '-01', '%Y-%m-%d') AS month_date,
       sum(deals) AS deals,
       CAST(round(sum(avg_price * deals) / CAST(sum(deals) AS double)) AS bigint) AS avg_price
FROM hive.team_prefect.apartments_stats
GROUP BY month
ORDER BY month;

-- 3 динамика цены за м2 по городам (line chart, серия = city)
SELECT date_parse(month || '-01', '%Y-%m-%d') AS month_date,
       city,
       sum(deals) AS deals,
       CAST(round(sum(avg_price_per_m2 * deals) / sum(deals)) AS bigint) AS avg_price_m2
FROM hive.team_prefect.apartments_stats
GROUP BY month, city
ORDER BY month, city;

-- 4 распределение сделок по городам (pie)
SELECT city,
       sum(deals) AS deals,
       round(100e0 * sum(deals) / sum(sum(deals)) OVER (), 2) AS share_pct
FROM hive.team_prefect.apartments_stats
GROUP BY city
ORDER BY deals DESC;

-- 5 рейтинг городов по цене за м2 (bar chart)
SELECT rank() OVER (ORDER BY sum(avg_price_per_m2 * deals) / sum(deals) DESC) AS place,
       city,
       CAST(round(sum(avg_price_per_m2 * deals) / sum(deals)) AS bigint) AS avg_price_m2,
       min(min_price) AS min_price,
       max(max_price) AS max_price
FROM hive.team_prefect.apartments_stats
GROUP BY city
ORDER BY place;

-- 6 сравнение цен по числу комнат в каждом городе (heatmap или bar)
SELECT city,
       rooms,
       sum(deals) AS deals,
       CAST(round(sum(avg_price * deals) / CAST(sum(deals) AS double)) AS bigint) AS avg_price
FROM hive.team_prefect.apartments_stats
GROUP BY city, rooms
ORDER BY city, rooms;

-- 7 отклонение цены города от средней по всем городам за месяц (join)
WITH by_city AS (
    SELECT month, city,
           sum(avg_price_per_m2 * deals) / sum(deals) AS price_m2
    FROM hive.team_prefect.apartments_stats
    GROUP BY month, city
),
by_month AS (
    SELECT month,
           sum(avg_price_per_m2 * deals) / sum(deals) AS price_m2
    FROM hive.team_prefect.apartments_stats
    GROUP BY month
)
SELECT date_parse(c.month || '-01', '%Y-%m-%d') AS month_date,
       c.city,
       CAST(round(c.price_m2) AS bigint) AS city_price_m2,
       CAST(round(m.price_m2) AS bigint) AS all_price_m2,
       round(100 * (c.price_m2 / m.price_m2 - 1), 1) AS diff_pct
FROM by_city c
JOIN by_month m ON m.month = c.month
ORDER BY month_date, c.city;
