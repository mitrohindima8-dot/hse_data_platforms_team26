#!/usr/bin/env bash
set -euo pipefail

# Пути передаются через переменные окружения.
src="${SOURCE_CSV:?Укажите путь к исходному CSV}"
csv="${TEAM_CSV:?Укажите путь к командной копии CSV}"

# Копирует CSV в каталог команды. Существующую копию сверяет с оригиналом.
cp --update=none -- "$src" "$csv"
cmp -- "$src" "$csv"

# Проверяет заголовок и ширину записей. В stdout выводит только число записей.
python3 - "$csv" <<'PY'
import csv
import sys

expected_header = [
    "pickup_day", "pickup_zone_id", "passenger_count", "trip_distance",
    "amount_cents", "vendor_id", "pickup_at", "dropoff_at",
]

with open(sys.argv[1], encoding="utf-8", newline="") as file:
    rows = csv.reader(file, strict=True)
    header = next(rows, None)
    if header != expected_header:
        sys.exit(f"Неожиданный заголовок CSV: {header!r}")

    count = 0
    for row in rows:
        if len(row) != len(expected_header):
            sys.exit(f"Неверное число полей у записи до строки {rows.line_num}")
        count += 1

    print(count)
PY
