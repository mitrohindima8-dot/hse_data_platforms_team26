import json
from getpass import getpass

import requests

BASE = "http://127.0.0.1:18126"
session = requests.Session()


def api(method, path, **kwargs):
    response = session.request(
        method, BASE + path, timeout=120, **kwargs
    )
    if not response.ok:
        raise RuntimeError(
            f"{method} {path}: {response.status_code}\n"
            f"{response.text[:2000]}"
        )
    return response.json()


# Авторизация в Superset
password = getpass("Superset password: ")

auth = api("POST", "/api/v1/security/login", json={
    "username": "team26",
    "password": password,
    "provider": "db",
    "refresh": True,
})

del password

session.headers.update({
    "Authorization": "Bearer " + auth["access_token"],
    "Referer": BASE + "/",
})

csrf = api("GET", "/api/v1/security/csrf_token/")
session.headers["X-CSRFToken"] = csrf["result"]

print("Authorization OK")


# Подключение Cloudberry
databases = api("GET", "/api/v1/database/")["result"]

database = next(
    d for d in databases
    if d["database_name"] == "Cloudberry Team 26"
)

db_id = database["id"]
print("Cloudberry ID:", db_id)


# Виртуальный датасет
sql = """
SELECT
    t.pickup_day,
    t.pickup_at,
    EXTRACT(HOUR FROM t.pickup_at)::integer AS pickup_hour,
    t.pickup_zone_id,
    COALESCE(z.borough, 'Unknown') AS borough,
    COALESCE(z.zone, 'Unknown') AS zone,
    t.passenger_count,
    t.trip_distance,
    t.amount_cents / 100.0 AS revenue_usd,
    t.vendor_id
FROM team26.team26_taxi t
LEFT JOIN public.taxi_zones z
    ON t.pickup_zone_id = z.location_id
WHERE t.pickup_at >= TIMESTAMP '2024-01-01'
  AND t.pickup_at < TIMESTAMP '2024-02-01'
"""

datasets = api("GET", "/api/v1/dataset/")["result"]

dataset = next(
    (d for d in datasets
     if d["table_name"] == "user26_taxi_analysis"),
    None
)

if dataset is None:
    dataset = api("POST", "/api/v1/dataset/", json={
        "database": db_id,
        "schema": "team26",
        "table_name": "user26_taxi_analysis",
        "sql": sql,
    })

ds_id = dataset["id"]
print("Dataset ID:", ds_id)


# Dashboard
dashboards = api("GET", "/api/v1/dashboard/")["result"]

dashboard = next(
    (d for d in dashboards
     if d["dashboard_title"] == "user26"),
    None
)

if dashboard is None:
    dashboard = api("POST", "/api/v1/dashboard/", json={
        "dashboard_title": "user26",
        "slug": "user26",
        "published": True,
    })

dash_id = dashboard["id"]
print("Dashboard ID:", dash_id)


# Метрики
def metric(label, expression):
    return {
        "expressionType": "SQL",
        "sqlExpression": expression,
        "label": label,
        "optionName": label.replace(" ", "_"),
        "hasCustomLabel": True,
    }


trips = metric("Trips", "COUNT(*)")
revenue = metric("Revenue USD", "SUM(revenue_usd)")
avg_check = metric("Average fare", "AVG(revenue_usd)")
avg_distance = metric("Average distance", "AVG(trip_distance)")

existing = {
    c["slice_name"]: c["id"]
    for c in api("GET", "/api/v1/chart/")["result"]
}

charts = []


# Создание и проверка визуализации
def create_chart(name, viz, m, column=None, limit=100,
                 fmt=",.0f", sort_by_dimension=False):

    params = {
        "datasource": f"{ds_id}__table",
        "viz_type": viz,
        "adhoc_filters": [],
        "time_range": "No filter",
        "row_limit": limit,
        "number_format": fmt,
        "y_axis_format": fmt,
        "color_scheme": "supersetColors",
    }

    if viz == "big_number_total":
        params.update({
            "metric": m,
            "y_axis_format": fmt,
            "header_font_size": 0.4,
            "subheader_font_size": 0.15,
        })

    elif viz == "pie":
        params.update({
            "metric": m,
            "groupby": [column],
            "show_legend": True,
            "show_labels": True,
            "label_type": "key_percent",
            "donut": True,
        })

    else:
        params.update({
            "x_axis": column,
            "metrics": [m],
            "groupby": [],
            "orientation": "vertical",
            "show_legend": False,
            "show_value": True,
            "x_axis_sort_asc": sort_by_dimension,
        })

    query = {
        "columns": [column] if column else [],
        "metrics": [m],
        "filters": [],
        "extras": {"having": "", "where": ""},
        "time_range": "No filter",
        "orderby": (
            [[column, True]] if sort_by_dimension
            else [[m, False]] if column
            else []
        ),
        "row_limit": limit,
        "post_processing": [],
    }

    context = {
        "datasource": {"id": ds_id, "type": "table"},
        "force": False,
        "queries": [query],
        "form_data": params,
        "result_format": "json",
        "result_type": "full",
    }

    # Проверяем, что запрос возвращает данные
    result = api(
        "POST", "/api/v1/chart/data", json=context
    )["result"][0]

    if result.get("error"):
        raise RuntimeError(result["error"])

    if not result.get("data"):
        raise RuntimeError(f"No data: {name}")

    print("Query OK:", name, result["data"][:1])

    payload = {
        "slice_name": name,
        "viz_type": viz,
        "datasource_id": ds_id,
        "datasource_type": "table",
        "params": json.dumps(params),
        "query_context": json.dumps(context),
        "dashboards": [dash_id],
    }

    if name in existing:
        chart_id = existing[name]
        api("PUT", f"/api/v1/chart/{chart_id}", json=payload)
    else:
        chart_id = api(
            "POST", "/api/v1/chart/", json=payload
        )["id"]

    charts.append((chart_id, name))
    print("Chart OK:", chart_id, name)


# KPI
create_chart("user26 | Total trips", "big_number_total", trips)

create_chart("user26 | Revenue USD", "big_number_total",
             revenue, fmt="$,.2f")

create_chart("user26 | Average fare", "big_number_total",
             avg_check, fmt="$,.2f")

create_chart("user26 | Average distance", "big_number_total",
             avg_distance, fmt=",.2f")


# Графики
create_chart("user26 | Trips by hour", "echarts_timeseries_bar",
             trips, "pickup_hour", 24, sort_by_dimension=True)

create_chart("user26 | Trips by borough", "pie",
             trips, "borough")

create_chart("user26 | Top 10 pickup zones", "echarts_timeseries_bar",
             trips, "zone", 10)

create_chart("user26 | Revenue by vendor", "echarts_timeseries_bar",
             revenue, "vendor_id", 20, fmt="$,.0f")


# Расположение графиков
layout = {
    "DASHBOARD_VERSION_KEY": "v2",
    "ROOT_ID": {
        "id": "ROOT_ID",
        "type": "ROOT",
        "children": ["GRID_ID"],
    },
    "GRID_ID": {
        "id": "GRID_ID",
        "type": "GRID",
        "children": [],
        "parents": ["ROOT_ID"],
    },
    "HEADER_ID": {
        "id": "HEADER_ID",
        "type": "HEADER",
        "meta": {"text": "user26"},
    },
}

rows = [charts[:4], charts[4:6], charts[6:8]]

for i, row in enumerate(rows):
    row_id = f"ROW-{i}"
    layout["GRID_ID"]["children"].append(row_id)

    layout[row_id] = {
        "id": row_id,
        "type": "ROW",
        "children": [],
        "parents": ["ROOT_ID", "GRID_ID"],
        "meta": {"background": "BACKGROUND_TRANSPARENT"},
    }

    for chart_id, name in row:
        key = f"CHART-{chart_id}"
        layout[row_id]["children"].append(key)

        layout[key] = {
            "id": key,
            "type": "CHART",
            "children": [],
            "parents": ["ROOT_ID", "GRID_ID", row_id],
            "meta": {
                "chartId": chart_id,
                "sliceName": name,
                "width": 12 // len(row),
                "height": 20 if i == 0 else 50,
            },
        }

api("PUT", f"/api/v1/dashboard/{dash_id}", json={
    "position_json": json.dumps(layout),
    "published": True,
})

print("\nDASHBOARD CREATED")
print("Charts:", len(charts))
print(f"http://localhost:18126/superset/dashboard/{dash_id}/")
