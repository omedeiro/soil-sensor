#!/usr/bin/env python3
"""
Generate Grafana dashboards from centralized sensor configuration.

This script reads sensors-config.json and generates two dashboards with all
sensor configurations, labels, colors, and filters:

  * soil-moisture-main.json — the main dashboard. No template variables: a
    "Needs Water" tile and one status card per plant, the status strip, the
    current-moisture bar gauge, one trace panel per plant (two columns), and
    the ambient climate panels.
  * sensor-explorer.json — the Sensor dropdown and every panel that filters on
    it (plant heading, current levels, overlaid moisture trends, raw ADC).

Usage:
    ./generate-dashboard.py

Output:
    grafana-dashboards/soil-moisture-main.json
    grafana-dashboards/sensor-explorer.json
"""

import json
import sys
from pathlib import Path

# Every trend query aggregates with `every: v.windowPeriod`, which Grafana
# derives from the dashboard time range and the panel's pixel width, so a
# 6-hour view and a 1-year view both return roughly one point per pixel.
# A hard-coded `every: 5m` returns ~105k points per series for a year and
# Grafana truncates the result at 10x the panel width ("A query returned too
# many datapoints...").
#
# This is the panel's "Min interval": the floor for v.windowPeriod. Sensors
# post every 5 minutes, so a finer window would only produce empty buckets.
TREND_MIN_INTERVAL = "5m"


def load_config():
    """Load the centralized sensor configuration."""
    config_file = Path(__file__).parent / "sensors-config.json"
    with open(config_file) as f:
        return json.load(f)


def create_dropdown_options(sensors):
    """Create dropdown variable options from sensor config."""
    options = [
        {
            "text": "All",
            "value": "$__all",
            "selected": True
        }
    ]
    
    for sensor in sensors:
        options.append({
            "text": sensor["plant"],
            "value": sensor["id"],
            "selected": False
        })
    
    return options


def create_field_override(sensor, is_bargauge=False):
    """Create field override for a sensor with colors and display name."""
    override = {
        "matcher": {
            "id": "byRegexp",
            "options": f".*{sensor['id']}.*"
        },
        "properties": [
            {
                "id": "displayName",
                "value": sensor["plant"]
            }
        ]
    }
    
    # Bar gauge needs threshold-based colors
    if is_bargauge:
        override["properties"].extend([
            {
                "id": "thresholds",
                "value": {
                    "mode": "absolute",
                    "steps": sensor["colorSteps"]
                }
            },
            {
                "id": "color",
                "value": {
                    "mode": "thresholds"
                }
            }
        ])
    else:
        # Time series uses fixed colors
        override["properties"].append({
            "id": "color",
            "value": {
                "mode": "fixed",
                "fixedColor": sensor["color"]
            }
        })
    
    return override


# Status colors for "how dry is this plant": below thresholds.low, between
# low and medium, at or above medium. Used by the plant cards and the dry-zone
# band on the per-plant charts.
STATUS_COLORS = ("red", "yellow", "green")

# Fixed lookback for the "now" tiles at the top (plant cards and Needs Water).
# Matches the dashboard's default range, so the sparkline shows the same week
# as the charts below on first load.
CARD_LOOKBACK = "-7d"


def tile_grid(count, y, h, max_per_row=4):
    """Lay out `count` equal tiles in balanced rows starting at grid row y.

    Every row spans all 24 columns (1-4 tiles -> w 24/12/8/6), and no row is
    ever a lone tile when count >= 2. Returns (cells, next_y); cells are in
    reading order, which is also the order Grafana stacks them on a phone.
    """
    rows = -(-count // max_per_row)
    base, extra = divmod(count, rows)
    cells = []
    for r in range(rows):
        per = base + (1 if r < extra else 0)
        w = 24 // per
        cells += [{"x": c * w, "y": y + r * h, "w": w, "h": h} for c in range(per)]
    return cells, y + rows * h


def two_column_grid(count, y, h):
    """Lay out `count` panels in pairs of w=12; an odd last panel is w=24.

    Returns (cells, next_y).
    """
    cells = []
    for i in range(count):
        last_odd = (i == count - 1 and count % 2 == 1)
        cells.append({
            "x": 0 if last_odd else (i % 2) * 12,
            "y": y + (i // 2) * h,
            "w": 24 if last_odd else 12,
            "h": h
        })
    return cells, y + -(-count // 2) * h


def create_row_panel(title, panel_id, y):
    """An expanded section header row (no datasource, no queries)."""
    return {
        "id": panel_id,
        "type": "row",
        "title": title,
        "gridPos": {"x": 0, "y": y, "w": 24, "h": 1},
        "collapsed": False,
        "panels": []
    }


def create_needs_water_panel(sensors, grafana_config, grid_pos):
    """Count of plants whose latest reading is below their thresholds.low.

    Shows "All good" on green at 0 and the count on red otherwise. Each
    sensor is compared against its own threshold from sensors-config.json.
    It looks back CARD_LOOKBACK, the same window the plant cards use, so the
    count always equals the number of red cards: a dry plant whose sensor
    has gone silent is still counted on its last known value.
    """
    dry_clause = " or ".join(
        f'(r.device_id == "{s["id"]}" and r._value < {float(s["thresholds"]["low"])})'
        for s in sensors
    )
    query = (
        f'from(bucket: "{grafana_config["bucket"]}")\n'
        f'  |> range(start: {CARD_LOOKBACK})\n'
        f'  |> filter(fn: (r) => r._measurement == "{grafana_config["measurement"]}")\n'
        f'  |> filter(fn: (r) => r.location != "backyard")\n'
        f'  |> filter(fn: (r) => r._field == "moisture")\n'
        f'  |> filter(fn: (r) => r.device_id =~ /{all_sensors_filter(sensors)}/)\n'
        f'  |> group(columns: ["device_id"])\n'
        f'  |> last()\n'
        f'  |> map(fn: (r) => ({{r with _value: if {dry_clause} then 1.0 else 0.0}}))\n'
        f'  |> group()\n'
        f'  |> sum()'
    )
    return {
        "id": 10,
        "type": "stat",
        "title": "💧 Needs Water",
        "gridPos": grid_pos,
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": query,
                "refId": "A"
            }
        ],
        "options": {
            "graphMode": "none",
            "colorMode": "background",
            "textMode": "value",
            "reduceOptions": {
                "values": False,
                "calcs": ["lastNotNull"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "unit": "none",
                "decimals": 0,
                "noValue": "No readings",
                "mappings": [
                    {
                        "type": "value",
                        "options": {
                            "0": {"text": "All good", "color": "green", "index": 0}
                        }
                    }
                ],
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": "green", "value": None},
                        {"color": "red", "value": 1}
                    ]
                }
            },
            "overrides": []
        }
    }


def create_plant_card_panel(sensor, panel_id, grid_pos, grafana_config):
    """One status card per plant: current moisture, sparkline, reading age.

    Target A is the hourly last value over a fixed CARD_LOOKBACK window (the
    final point is the latest reading). It deliberately does not follow the
    dashboard time picker: the card is a "now" status, so it must agree with
    Needs Water and the bar gauge even when a viewer zooms the charts into a
    past range. Target B is the number of seconds
    since the plant's last reading over a fixed 30-day lookback, so a silent
    sensor keeps its last value and its "Last reading" tile goes yellow then
    red instead of the card going blank. Moisture is colored by the plant's
    thresholds.low / thresholds.medium.
    """
    base = (
        f'from(bucket: "{grafana_config["bucket"]}")\n'
        '  |> range(start: {range})\n'
        f'  |> filter(fn: (r) => r._measurement == "{grafana_config["measurement"]}")\n'
        f'  |> filter(fn: (r) => r._field == "moisture")\n'
        f'  |> filter(fn: (r) => r.device_id == "{sensor["id"]}")\n'
        '  |> group()\n'
    )
    moisture_query = (
        base.replace("{range}", CARD_LOOKBACK)
        + '  |> sort(columns: ["_time"])\n'
        + '  |> aggregateWindow(every: 1h, fn: last, createEmpty: false)\n'
        # Drop the tag columns group() turned into string fields, so the card
        # gets one plain time/value series.
        + '  |> keep(columns: ["_time", "_value"])'
    )
    age_query = (
        base.replace("{range}", "-30d")
        + '  |> max(column: "_time")\n'
        + '  |> map(fn: (r) => ({_time: r._time, _value: float(v: int(v: now()) - int(v: r._time)) / 1000000000.0}))'
    )
    thresholds = sensor["thresholds"]
    return {
        "id": panel_id,
        "type": "stat",
        "title": sensor["plant"],
        "gridPos": grid_pos,
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": moisture_query,
                "refId": "A"
            },
            {
                "query": age_query,
                "refId": "B"
            }
        ],
        "options": {
            "graphMode": "area",
            "colorMode": "value",
            "textMode": "value_and_name",
            "justifyMode": "auto",
            "orientation": "auto",
            "wideLayout": True,
            "reduceOptions": {
                "values": False,
                "calcs": ["lastNotNull"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "unit": "percent",
                "decimals": 0,
                "min": 0,
                "max": 100,
                "noValue": "–",
                "mappings": [],
                "color": {"mode": "thresholds"},
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": STATUS_COLORS[0], "value": None},
                        {"color": STATUS_COLORS[1], "value": thresholds["low"]},
                        {"color": STATUS_COLORS[2], "value": thresholds["medium"]}
                    ]
                }
            },
            "overrides": [
                {
                    "matcher": {"id": "byFrameRefID", "options": "A"},
                    "properties": [
                        {"id": "displayName", "value": "Moisture"}
                    ]
                },
                {
                    "matcher": {"id": "byFrameRefID", "options": "B"},
                    "properties": [
                        {"id": "displayName", "value": "Last reading"},
                        {"id": "unit", "value": "s"},
                        {"id": "decimals", "value": 0},
                        {
                            "id": "thresholds",
                            "value": {
                                "mode": "absolute",
                                "steps": [
                                    {"color": "green", "value": None},
                                    {"color": "yellow", "value": 900},
                                    {"color": "red", "value": 3600}
                                ]
                            }
                        }
                    ]
                }
            ]
        }
    }


def create_dashboard(config):
    """Create the main dashboard.

    Top to bottom (which is also the order a phone stacks the panels in):

      1. "Needs Water" plus one status card per plant, in balanced rows
      2. status strip: System Status, Raspberry Pi Uptime, Last Updated
      3. row "Moisture by plant": the current-moisture bar gauge, then one
         trace per plant in two columns
      4. row "Ambient climate": temperature/humidity stats and trends

    Everything per-plant is generated from sensors-config.json, so adding a
    sensor there adds its card, bar and chart and re-flows the grid.

    This dashboard deliberately has no template variables, so the
    current-moisture bar gauge here filters on the configured sensor ids
    rather than the Sensor dropdown. The panels that only make sense next to
    that dropdown live on the sensor explorer dashboard (see
    create_sensor_explorer_dashboard).
    """
    sensors = config["sensors"]
    grafana_config = config["grafana"]
    climate_sensors = config.get("climate_sensors", [])

    panels = []

    # Hero grid: slot 0 answers "does anything need water?", then one card
    # per plant in config order.
    tiles, y = tile_grid(1 + len(sensors), 0, 4)
    panels.append(create_needs_water_panel(sensors, grafana_config, tiles[0]))
    panels += [
        create_plant_card_panel(sensor, 201 + index, tiles[index + 1], grafana_config)
        for index, sensor in enumerate(sensors)
    ]

    # Status strip.
    status_height = 3
    panels += [
        create_system_status_panel(
            sensors, climate_sensors, grafana_config, y,
            grid_pos={"x": 0, "y": y, "w": 8, "h": status_height}),
        create_rpi_uptime_panel(
            grafana_config, y,
            grid_pos={"x": 8, "y": y, "w": 8, "h": status_height}),
        create_last_updated_panel(
            grafana_config, y,
            grid_pos={"x": 16, "y": y, "w": 8, "h": status_height}),
    ]
    y += status_height

    # Moisture section: bar gauge, then one chart per plant in two columns.
    panels.append(create_row_panel("Moisture by plant", 900, y))
    y += 1
    bar_height = max(6, len(sensors))
    panels.append(create_current_moisture_panel(
        sensors,
        grafana_config,
        y,
        device_filter=all_sensors_filter(sensors),
        grid_pos={"x": 0, "y": y, "w": 24, "h": bar_height}
    ))
    y += bar_height
    chart_cells, y = two_column_grid(len(sensors), y, 7)
    panels += [
        create_single_plant_moisture_panel(sensor, 101 + index, chart_cells[index], grafana_config)
        for index, sensor in enumerate(sensors)
    ]

    # Ambient climate section.
    panels.append(create_row_panel("Ambient climate", 901, y))
    y += 1
    climate_stat_height = 4
    panels += [
        create_temperature_stat_panel(
            climate_sensors, grafana_config, y,
            grid_pos={"x": 0, "y": y, "w": 12, "h": climate_stat_height}),
        create_humidity_stat_panel(
            climate_sensors, grafana_config, y,
            grid_pos={"x": 12, "y": y, "w": 12, "h": climate_stat_height}),
    ]
    y += climate_stat_height
    climate_trend_height = 8
    panels += [
        create_temperature_trends_panel(
            climate_sensors, grafana_config, y,
            grid_pos={"x": 0, "y": y, "w": 12, "h": climate_trend_height}),
        create_humidity_trends_panel(
            climate_sensors, grafana_config, y,
            grid_pos={"x": 12, "y": y, "w": 12, "h": climate_trend_height}),
    ]

    # Grafana stacks panels full-width in (y, x) order on narrow screens, so
    # the array order is the phone reading order.
    panels.sort(key=lambda p: (p["gridPos"]["y"], p["gridPos"]["x"]))

    return {
        "id": None,
        "uid": "soil-moisture-main-v2",
        "title": "🌱 Soil Moisture Dashboard",
        "description": "Main dashboard for monitoring soil moisture across all sensors - Mobile optimized",
        "tags": ["overview", "sensors"],
        "style": "dark",
        "timezone": "browser",
        "editable": True,
        "graphTooltip": 1,
        "refresh": "5m",
        "time": {
            "from": "now-7d",
            "to": "now"
        },
        "fiscalYearStartMonth": 0,
        "liveNow": False,
        "schemaVersion": 38,
        "version": 7,
        "templating": {
            "list": []
        },
        "panels": panels
    }


def create_sensor_explorer_dashboard(config):
    """Create the sensor explorer dashboard: the Sensor dropdown and its panels.

    These panels all filter on ${sensor}, so they only make sense next to the
    selector. They used to live on the main dashboard above the per-plant
    traces.
    """
    sensors = config["sensors"]
    grafana_config = config["grafana"]

    plant_name_y = 0
    current_moisture_y = plant_name_y + 3
    moisture_trends_y = current_moisture_y + 8
    raw_adc_y = moisture_trends_y + 10

    return {
        "id": None,
        "uid": "sensor-explorer-v1",
        "title": "🔍 Sensor Explorer",
        "description": "Pick a plant (or All) from the Sensor dropdown to compare current levels, moisture trends, and raw ADC values",
        "tags": ["overview", "sensors", "explorer"],
        "style": "dark",
        "timezone": "browser",
        "editable": True,
        "graphTooltip": 1,
        "refresh": "5m",
        "time": {
            "from": "now-7d",
            "to": "now"
        },
        "fiscalYearStartMonth": 0,
        "liveNow": False,
        "schemaVersion": 38,
        "version": 1,
        "templating": {
            "list": [
                {
                    "name": "sensor",
                    "label": "Sensor",
                    "type": "custom",
                    "description": "Select sensor to view",
                    "query": ", ".join(f'{s["plant"]} : {s["id"]}' for s in sensors),
                    "includeAll": True,
                    "multi": False,
                    "allValue": ".*",
                    "current": {
                        "selected": True,
                        "text": "All",
                        "value": "$__all"
                    },
                    "options": create_dropdown_options(sensors),
                    "skipUrlSync": False,
                    "sort": 1
                }
            ]
        },
        "panels": [
            create_plant_name_panel(sensors, grafana_config, plant_name_y),
            create_current_moisture_panel(sensors, grafana_config, current_moisture_y),
            create_moisture_trends_panel(sensors, grafana_config, moisture_trends_y),
            create_raw_adc_panel(sensors, grafana_config, raw_adc_y)
        ]
    }


def create_plant_name_panel(sensors, grafana_config, y_pos):
    """Create the plant name heading panel with dynamic color matching."""
    # Build the Flux if/else chain for sensor-to-plant mapping
    flux_conditions = []
    for sensor in sensors:
        flux_conditions.append(f'  else if sensor == "{sensor["id"]}" then [{{_time: now(), _value: "{sensor["plant"]}", _field: "plant_name"}}]')
    
    flux_query = f'''import "array"
import "experimental"

sensor = "${{sensor}}"

data = if sensor == ".*" then [{{_time: now(), _value: "All Plants", _field: "plant_name"}}]
{chr(10).join(flux_conditions)}
  else [{{_time: now(), _value: "All Plants", _field: "plant_name"}}]

array.from(rows: data)'''
    
    # Build value mappings for colors
    mappings = [
        {
            "type": "value",
            "options": {
                "All Plants": {
                    "color": "#5794F2",
                    "index": 0
                }
            }
        }
    ]
    
    for i, sensor in enumerate(sensors):
        mappings.append({
            "type": "value",
            "options": {
                sensor["plant"]: {
                    "color": sensor["color"],
                    "index": i + 1
                }
            }
        })
    
    return {
        "id": 1001,
        "type": "stat",
        "title": "",
        "gridPos": {"x": 0, "y": y_pos, "w": 24, "h": 3},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": flux_query,
                "refId": "A"
            }
        ],
        "options": {
            "graphMode": "none",
            "colorMode": "background",
            "textMode": "value",
            "reduceOptions": {
                "values": True,
                "fields": "/_value/",
                "calcs": ["lastNotNull"]
            },
            "text": {
                "titleSize": 16,
                "valueSize": 48
            }
        },
        "transparent": False,
        "fieldConfig": {
            "defaults": {
                "mappings": mappings,
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": "blue", "value": None}
                    ]
                }
            },
            "overrides": []
        }
    }


def create_system_status_panel(sensors, climate_sensors, grafana_config, y_pos, grid_pos=None):
    """Create the System Status stat panel.

    Counts all sensors defined in sensors-config.json (soil + climate) by
    device_id, so unknown devices don't inflate the count.
    """
    all_ids = [s["id"] for s in sensors] + [s["id"] for s in climate_sensors]
    total = len(all_ids)
    id_regex = "^(" + "|".join(all_ids) + ")$"
    return {
        "id": 1,
        "type": "stat",
        "title": "System Status",
        "gridPos": grid_pos or {"x": 0, "y": y_pos, "w": 8, "h": 4},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: -10m)\n  |> filter(fn: (r) => r._measurement == "sensor_heartbeat")\n  |> filter(fn: (r) => r.device_id =~ /{id_regex}/)\n  |> group(columns: ["device_id"])\n  |> count()\n  |> group()\n  |> count()',
                "refId": "A"
            }
        ],
        "options": {
            "graphMode": "none",
            "colorMode": "background",
            "textMode": "value_and_name",
            "reduceOptions": {
                "values": False,
                "calcs": ["lastNotNull"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "mappings": [],
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": "red", "value": None},
                        {"color": "yellow", "value": 1},
                        {"color": "green", "value": total}
                    ]
                },
                "unit": "short",
                "displayName": f"Sensors Online (of {total})"
            }
        }
    }


def create_rpi_uptime_panel(grafana_config, y_pos, grid_pos=None):
    """Create the Raspberry Pi Uptime stat panel."""
    return {
        "id": 998,
        "type": "stat",
        "title": "🖥️ Raspberry Pi Uptime",
        "gridPos": grid_pos or {"x": 8, "y": y_pos, "w": 8, "h": 4},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: -1h)\n  |> filter(fn: (r) => r._measurement == "rpi_system_metrics")\n  |> filter(fn: (r) => r._field == "uptime_seconds")\n  |> last()',
                "refId": "A"
            }
        ],
        "options": {
            "graphMode": "none",
            "colorMode": "value",
            "textMode": "value",
            "reduceOptions": {
                "values": False,
                "calcs": ["lastNotNull"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "mappings": [],
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": "blue", "value": None},
                        {"color": "green", "value": 3600},
                        {"color": "yellow", "value": 86400}
                    ]
                },
                "unit": "s",
                "decimals": 0,
                "displayName": "Server Uptime"
            }
        }
    }


def create_last_updated_panel(grafana_config, y_pos, grid_pos=None):
    """Create the Last Updated stat panel."""
    return {
        "id": 999,
        "type": "stat",
        "title": "Last Updated",
        "gridPos": grid_pos or {"x": 16, "y": y_pos, "w": 8, "h": 4},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: -1h)\n  |> filter(fn: (r) => r._measurement == "{grafana_config["measurement"]}")\n  |> filter(fn: (r) => r.location != "backyard")\n  |> filter(fn: (r) => r._field == "moisture")\n  |> group()\n  |> max(column: "_time")\n  |> map(fn: (r) => ({{_value: int(v: r._time) / int(v: 1000000)}}))',
                "refId": "A"
            }
        ],
        "options": {
            "graphMode": "none",
            "colorMode": "value",
            "textMode": "value",
            "reduceOptions": {
                "values": False,
                "calcs": ["lastNotNull"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "mappings": [],
                "thresholds": {
                    "mode": "absolute",
                    "steps": [{"color": "green", "value": None}]
                },
                "unit": "dateTimeFromNow",
                "decimals": 0,
                "displayName": "Data Last Received"
            }
        }
    }


def all_sensors_filter(sensors):
    """Flux regex matching every configured soil sensor.

    Used where the Sensor dropdown is not available (the main dashboard has no
    template variables), so the panel still shows exactly the configured
    sensors instead of whatever else has written to the measurement.
    """
    return "^(" + "|".join(s["id"] for s in sensors) + ")$"


def create_current_moisture_panel(sensors, grafana_config, y_pos,
                                  device_filter="^${sensor}$", grid_pos=None):
    """Create the Current Moisture Levels bar gauge panel.

    device_filter is the Flux regex the panel matches device_id against. It
    defaults to the Sensor dropdown; callers without that variable pass
    all_sensors_filter(sensors). grid_pos overrides the default full-width
    8-high placement at y_pos.
    """
    return {
        "id": 2,
        "type": "bargauge",
        "title": "Current Moisture Levels",
        "gridPos": grid_pos or {"x": 0, "y": y_pos, "w": 24, "h": 8},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: -10m)\n  |> filter(fn: (r) => r._measurement == "{grafana_config["measurement"]}")\n  |> filter(fn: (r) => r.location != "backyard")\n  |> filter(fn: (r) => r._field == "moisture")\n  |> filter(fn: (r) => r.device_id =~ /{device_filter}/)\n  |> group(columns: ["device_id"])\n  |> last()\n  |> sort(columns: ["device_id"])',
                "refId": "A"
            }
        ],
        "options": {
            "orientation": "horizontal",
            "displayMode": "gradient",
            "showUnfilled": True,
            "minVizWidth": 0,
            "minVizHeight": 10,
            "reduceOptions": {
                "values": False,
                "calcs": ["lastNotNull"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "unit": "percent",
                "min": 0,
                "max": 100,
                "decimals": 1,
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": "dark-green", "value": None},
                        {"color": "semi-dark-green", "value": 50},
                        {"color": "green", "value": 75}
                    ]
                },
                "mappings": [],
                "color": {"mode": "palette-classic"}
            },
            "overrides": [create_field_override(s, is_bargauge=True) for s in sensors]
        }
    }


def create_moisture_trends_panel(sensors, grafana_config, y_pos):
    """Create the Moisture Trends time series panel."""
    return {
        "id": 3,
        "type": "timeseries",
        "interval": TREND_MIN_INTERVAL,
        "title": "Moisture Trends",
        "gridPos": {"x": 0, "y": y_pos, "w": 24, "h": 10},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: v.timeRangeStart, stop: v.timeRangeStop)\n  |> filter(fn: (r) => r._measurement == "{grafana_config["measurement"]}")\n  |> filter(fn: (r) => r._field == "moisture")\n  |> filter(fn: (r) => r.location != "backyard")\n  |> filter(fn: (r) => r.device_id =~ /^${{sensor}}$/)\n  |> aggregateWindow(every: v.windowPeriod, fn: mean, createEmpty: false)',
                "refId": "A"
            }
        ],
        "options": {
            "tooltip": {"mode": "multi", "sort": "desc"},
            "legend": {
                "displayMode": "table",
                "placement": "bottom",
                "showLegend": True,
                "calcs": ["lastNotNull", "mean", "min", "max"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "custom": {
                    "drawStyle": "line",
                    "lineInterpolation": "smooth",
                    "lineWidth": 2,
                    "fillOpacity": 10,
                    "gradientMode": "none",
                    "spanNulls": 3600000,
                    "showPoints": "never",
                    "pointSize": 5,
                    "stacking": {"mode": "none", "group": "A"},
                    "axisPlacement": "auto",
                    "axisLabel": "Moisture %",
                    "scaleDistribution": {"type": "linear"}
                },
                "unit": "percent",
                "min": 0,
                "max": 100,
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": "transparent", "value": None},
                        {"color": "red", "value": 0},
                        {"color": "yellow", "value": 20},
                        {"color": "green", "value": 40},
                        {"color": "blue", "value": 80}
                    ]
                },
                "color": {"mode": "palette-classic"}
            },
            "overrides": [create_field_override(s) for s in sensors]
        }
    }


def create_single_plant_moisture_panel(sensor, panel_id, grid_pos, grafana_config):
    """Create a single-trace moisture time series panel for one plant.

    Unlike the overlay "Moisture Trends" panel, this always shows exactly one
    plant, so a single trace is easy to read. The plant's fancy name is used
    for the panel title and the series display name / legend / tooltip. The
    line keeps the plant's identity color; the area below the plant's
    thresholds.low is shaded red as a "dry zone".
    """
    plant_name = sensor["plant"]
    return {
        "id": panel_id,
        "type": "timeseries",
        "interval": TREND_MIN_INTERVAL,
        "title": plant_name,
        "gridPos": grid_pos,
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: v.timeRangeStart, stop: v.timeRangeStop)\n  |> filter(fn: (r) => r._measurement == "{grafana_config["measurement"]}")\n  |> filter(fn: (r) => r._field == "moisture")\n  |> filter(fn: (r) => r.device_id == "{sensor["id"]}")\n  |> aggregateWindow(every: v.windowPeriod, fn: mean, createEmpty: false)',
                "refId": "A"
            }
        ],
        "options": {
            "tooltip": {"mode": "single", "sort": "none"},
            "legend": {
                "displayMode": "table",
                "placement": "bottom",
                "showLegend": True,
                "calcs": ["lastNotNull", "mean", "min", "max"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "displayName": plant_name,
                "custom": {
                    "drawStyle": "line",
                    "lineInterpolation": "smooth",
                    "lineWidth": 2,
                    "fillOpacity": 10,
                    "gradientMode": "none",
                    "spanNulls": 3600000,
                    "showPoints": "never",
                    "pointSize": 5,
                    "stacking": {"mode": "none", "group": "A"},
                    "axisPlacement": "auto",
                    "axisLabel": "",
                    "thresholdsStyle": {"mode": "area"},
                    "scaleDistribution": {"type": "linear"}
                },
                "unit": "percent",
                "min": 0,
                "max": 100,
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": STATUS_COLORS[0], "value": None},
                        {"color": "transparent", "value": sensor["thresholds"]["low"]}
                    ]
                },
                "color": {"mode": "fixed", "fixedColor": sensor["color"]}
            },
            "overrides": []
        }
    }


def create_raw_adc_panel(sensors, grafana_config, y_pos):
    """Create the Raw ADC Values time series panel."""
    return {
        "id": 5,
        "type": "timeseries",
        "interval": TREND_MIN_INTERVAL,
        "title": "Raw ADC Values",
        "gridPos": {"x": 0, "y": y_pos, "w": 24, "h": 10},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: v.timeRangeStart, stop: v.timeRangeStop)\n  |> filter(fn: (r) => r._measurement == "{grafana_config["measurement"]}")\n  |> filter(fn: (r) => r._field == "raw_adc")\n  |> filter(fn: (r) => r.location != "backyard")\n  |> filter(fn: (r) => r.device_id =~ /^${{sensor}}$/)\n  |> aggregateWindow(every: v.windowPeriod, fn: mean, createEmpty: false)',
                "refId": "A"
            }
        ],
        "options": {
            "tooltip": {"mode": "multi", "sort": "desc"},
            "legend": {
                "displayMode": "table",
                "placement": "bottom",
                "showLegend": True,
                "calcs": ["lastNotNull", "mean", "min", "max"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "custom": {
                    "drawStyle": "line",
                    "lineInterpolation": "smooth",
                    "lineWidth": 2,
                    "fillOpacity": 10,
                    "gradientMode": "none",
                    "spanNulls": 3600000,
                    "showPoints": "never",
                    "pointSize": 5,
                    "stacking": {"mode": "none", "group": "A"},
                    "axisPlacement": "auto",
                    "axisLabel": "ADC Value",
                    "scaleDistribution": {"type": "linear"}
                },
                "unit": "short",
                "min": 0,
                "max": 1023,
                "thresholds": {
                    "mode": "absolute",
                    "steps": [{"color": "transparent", "value": None}]
                },
                "color": {"mode": "palette-classic"}
            },
            "overrides": [create_field_override(s) for s in sensors]
        }
    }


def create_climate_field_override(sensor):
    """Field override (display name + fixed color) for a climate sensor."""
    return {
        "matcher": {
            "id": "byRegexp",
            "options": f".*{sensor['id']}.*"
        },
        "properties": [
            {"id": "displayName", "value": sensor["label"]},
            {"id": "color", "value": {"mode": "fixed", "fixedColor": sensor["color"]}}
        ]
    }


def _climate_measurement(grafana_config):
    return grafana_config.get("climate_measurement", "climate_reading")


def create_temperature_stat_panel(climate_sensors, grafana_config, y_pos, grid_pos=None):
    """Current ambient temperature as a single number with °F unit."""
    measurement = _climate_measurement(grafana_config)
    return {
        "id": 20,
        "type": "stat",
        "title": "Ambient Temperature",
        "gridPos": grid_pos or {"x": 0, "y": y_pos, "w": 12, "h": 6},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: -30m)\n  |> filter(fn: (r) => r._measurement == "{measurement}")\n  |> filter(fn: (r) => r._field == "temperature_f")\n  |> group(columns: ["device_id"])\n  |> last()',
                "refId": "A"
            }
        ],
        "options": {
            "graphMode": "none",
            "colorMode": "value",
            "textMode": "value_and_name",
            "justifyMode": "auto",
            "reduceOptions": {
                "values": False,
                "calcs": ["lastNotNull"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "unit": "fahrenheit",
                "decimals": 1,
                "mappings": [],
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": "blue", "value": None},
                        {"color": "green", "value": 60},
                        {"color": "orange", "value": 80},
                        {"color": "red", "value": 90}
                    ]
                }
            },
            "overrides": [create_climate_field_override(s) for s in climate_sensors]
        }
    }


def create_humidity_stat_panel(climate_sensors, grafana_config, y_pos, grid_pos=None):
    """Current ambient humidity as a single number with % unit."""
    measurement = _climate_measurement(grafana_config)
    return {
        "id": 21,
        "type": "stat",
        "title": "Ambient Humidity",
        "gridPos": grid_pos or {"x": 12, "y": y_pos, "w": 12, "h": 6},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: -30m)\n  |> filter(fn: (r) => r._measurement == "{measurement}")\n  |> filter(fn: (r) => r._field == "humidity")\n  |> group(columns: ["device_id"])\n  |> last()',
                "refId": "A"
            }
        ],
        "options": {
            "graphMode": "none",
            "colorMode": "value",
            "textMode": "value_and_name",
            "justifyMode": "auto",
            "reduceOptions": {
                "values": False,
                "calcs": ["lastNotNull"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "unit": "humidity",
                "decimals": 1,
                "mappings": [],
                "thresholds": {
                    "mode": "absolute",
                    "steps": [
                        {"color": "red", "value": None},
                        {"color": "orange", "value": 30},
                        {"color": "green", "value": 40},
                        {"color": "blue", "value": 60}
                    ]
                }
            },
            "overrides": [create_climate_field_override(s) for s in climate_sensors]
        }
    }


def create_temperature_trends_panel(climate_sensors, grafana_config, y_pos, grid_pos=None):
    """Ambient temperature (°F) time series."""
    measurement = _climate_measurement(grafana_config)
    return {
        "id": 22,
        "type": "timeseries",
        "interval": TREND_MIN_INTERVAL,
        "title": "Ambient Temperature Trend (°F)",
        "gridPos": grid_pos or {"x": 0, "y": y_pos, "w": 24, "h": 10},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: v.timeRangeStart, stop: v.timeRangeStop)\n  |> filter(fn: (r) => r._measurement == "{measurement}")\n  |> filter(fn: (r) => r._field == "temperature_f")\n  |> aggregateWindow(every: v.windowPeriod, fn: mean, createEmpty: false)',
                "refId": "A"
            }
        ],
        "options": {
            "tooltip": {"mode": "multi", "sort": "desc"},
            "legend": {
                "displayMode": "table",
                "placement": "bottom",
                "showLegend": True,
                "calcs": ["lastNotNull", "mean", "min", "max"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "custom": {
                    "drawStyle": "line",
                    "lineInterpolation": "smooth",
                    "lineWidth": 2,
                    "fillOpacity": 10,
                    "gradientMode": "none",
                    "spanNulls": 3600000,
                    "showPoints": "never",
                    "pointSize": 5,
                    "stacking": {"mode": "none", "group": "A"},
                    "axisPlacement": "auto",
                    "axisLabel": "",
                    "scaleDistribution": {"type": "linear"}
                },
                "unit": "fahrenheit",
                "thresholds": {
                    "mode": "absolute",
                    "steps": [{"color": "transparent", "value": None}]
                },
                "color": {"mode": "palette-classic"}
            },
            "overrides": [create_climate_field_override(s) for s in climate_sensors]
        }
    }


def create_humidity_trends_panel(climate_sensors, grafana_config, y_pos, grid_pos=None):
    """Ambient humidity (%) time series."""
    measurement = _climate_measurement(grafana_config)
    return {
        "id": 23,
        "type": "timeseries",
        "interval": TREND_MIN_INTERVAL,
        "title": "Ambient Humidity Trend (%)",
        "gridPos": grid_pos or {"x": 0, "y": y_pos, "w": 24, "h": 10},
        "datasource": {
            "type": "influxdb",
            "uid": grafana_config["influxdb_datasource_uid"]
        },
        "targets": [
            {
                "query": f'from(bucket: "{grafana_config["bucket"]}")\n  |> range(start: v.timeRangeStart, stop: v.timeRangeStop)\n  |> filter(fn: (r) => r._measurement == "{measurement}")\n  |> filter(fn: (r) => r._field == "humidity")\n  |> aggregateWindow(every: v.windowPeriod, fn: mean, createEmpty: false)',
                "refId": "A"
            }
        ],
        "options": {
            "tooltip": {"mode": "multi", "sort": "desc"},
            "legend": {
                "displayMode": "table",
                "placement": "bottom",
                "showLegend": True,
                "calcs": ["lastNotNull", "mean", "min", "max"]
            }
        },
        "fieldConfig": {
            "defaults": {
                "custom": {
                    "drawStyle": "line",
                    "lineInterpolation": "smooth",
                    "lineWidth": 2,
                    "fillOpacity": 10,
                    "gradientMode": "none",
                    "spanNulls": 3600000,
                    "showPoints": "never",
                    "pointSize": 5,
                    "stacking": {"mode": "none", "group": "A"},
                    "axisPlacement": "auto",
                    "axisLabel": "",
                    "scaleDistribution": {"type": "linear"}
                },
                "unit": "humidity",
                "min": 0,
                "max": 100,
                "thresholds": {
                    "mode": "absolute",
                    "steps": [{"color": "transparent", "value": None}]
                },
                "color": {"mode": "palette-classic"}
            },
            "overrides": [create_climate_field_override(s) for s in climate_sensors]
        }
    }


def main():
    """Main function to generate the dashboard."""
    import subprocess
    
    # Run validation first
    print("Validating configuration...")
    result = subprocess.run([sys.executable, Path(__file__).parent / "validate-config.py"], 
                          capture_output=True, text=True, check=False)
    
    if result.returncode != 0:
        print(result.stdout)
        print(result.stderr)
        print("\n✗ Configuration validation failed. Fix errors before generating dashboard.")
        sys.exit(1)
    
    print("✓ Configuration valid\n")
    
    print("Loading sensor configuration...")
    config = load_config()
    
    print(f"Generating dashboards for {len(config['sensors'])} sensors...")

    # Write to the repo-root grafana-dashboards/ (the directory
    # upload-dashboard-to-pi.sh and import-all-dashboards.sh deploy from)
    dashboard_dir = Path(__file__).parent.parent / "grafana-dashboards"
    outputs = [
        ("soil-moisture-main.json", create_dashboard(config)),
        ("sensor-explorer.json", create_sensor_explorer_dashboard(config)),
    ]

    for filename, dashboard in outputs:
        output_file = dashboard_dir / filename
        print(f"Writing dashboard to {output_file}...")
        with open(output_file, 'w') as f:
            json.dump(dashboard, f, indent=2)

    print("✓ Dashboards generated successfully!")
    print("\nSensors configured:")
    for sensor in config['sensors']:
        print(f"  - {sensor['id']}: {sensor['plant']} ({sensor['location']})")
    
    print("\nTo upload the main dashboard to Grafana, run:")
    print("  ./upload-dashboard-to-pi.sh")
    print("To upload every dashboard, run:")
    print("  ../grafana-dashboards/import-all-dashboards.sh")


if __name__ == "__main__":
    main()
