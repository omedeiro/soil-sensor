#!/usr/bin/env python3
"""Standalone plant monitoring site: a small web server in front of InfluxDB.

Serves the static page in ./static and two read-only JSON endpoints:

    GET /api/status            what every plant, sensor and the Pi look like now
    GET /api/history?range=7d  moisture, climate and Pi trends (6h, 24h, 7d, 30d)
    GET /healthz               liveness for systemd / the tunnel

The browser never talks to InfluxDB and never sees the token. Every Flux query
is a fixed template; the only request input is `range`, which must be one of
the keys of RANGES. Responses are cached, so a busy public page costs InfluxDB
a handful of queries a minute at most.

Python 3 standard library only. Configuration comes from the environment
(see soil-site.env.example); nothing secret belongs in this repository.

    INFLUX_TOKEN=... ./server.py            # against the real database
    ./server.py --demo                      # synthetic data, no database
"""

from __future__ import annotations

import argparse
import csv
import gzip
import io
import json
import math
import os
import random
import re
import sys
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

HERE = Path(__file__).resolve().parent
STATIC_DIR = HERE / "static"
DEFAULT_CONFIG = HERE.parent / "sensors-config.json"

MINUTE, HOUR, DAY = 60, 3600, 86400

# range key -> (lookback seconds, aggregateWindow seconds, cache seconds)
RANGES = {
    "6h": (6 * HOUR, 5 * MINUTE, 60),
    "24h": (24 * HOUR, 5 * MINUTE, 60),
    "7d": (7 * DAY, 30 * MINUTE, 5 * MINUTE),
    "30d": (30 * DAY, 2 * HOUR, 10 * MINUTE),
}
DEFAULT_RANGE = "24h"

# A sensor that has been silent this long is shown as offline. Same figure as
# check-sensor-health.sh (--alert-minutes), so the page and Slack agree.
OFFLINE_AFTER_S = 15 * MINUTE

# Watering detection, matching the Grafana watering-history dashboard: a rise
# of 8 points or more over a short interval counts as a watering.
WATERING_MIN_RISE = 8.0
WATERING_LOOKBACK_S = 45 * MINUTE
WATERING_MERGE_S = 3 * HOUR

TREND_WINDOW_S = 15 * MINUTE      # resolution of the 30-day series behind the cards
TREND_LOOKBACK_S = 30 * DAY
STATUS_CACHE_S = 60

SAFE_NAME = re.compile(r"^[A-Za-z0-9_.-]+$")


# ─────────────────────────────────────────────────────────────────────────────
# Data sources
# ─────────────────────────────────────────────────────────────────────────────
class InfluxError(Exception):
    """The database could not be reached or refused the query."""


class InfluxSource:
    """Reads from InfluxDB 2.x over its HTTP query API."""

    def __init__(self, url, token, org, bucket, timeout=15):
        for label, value in (("INFLUX_ORG", org), ("INFLUX_BUCKET", bucket)):
            if not SAFE_NAME.match(value):
                raise ValueError(f"{label} may only contain letters, digits, '.', '_' and '-'")
        self.url = url.rstrip("/")
        self.token = token
        self.org = org
        self.bucket = bucket
        self.timeout = timeout

    def _query(self, flux):
        request = urllib.request.Request(
            f"{self.url}/api/v2/query?org={self.org}",
            data=flux.encode(),
            method="POST",
            headers={
                "Authorization": f"Token {self.token}",
                "Content-Type": "application/vnd.flux",
                "Accept": "application/csv",
            },
        )
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                return parse_influx_csv(response.read().decode("utf-8", "replace"))
        except urllib.error.HTTPError as exc:
            # Never echo the response body: it can quote the query and headers.
            raise InfluxError(f"InfluxDB answered HTTP {exc.code}") from None
        except (urllib.error.URLError, OSError, TimeoutError) as exc:
            reason = getattr(exc, "reason", exc)
            raise InfluxError(f"InfluxDB is unreachable ({reason})") from None

    def _select(self, measurement, fields, lookback_s):
        field_clause = " or ".join(f'r._field == "{f}"' for f in fields)
        return (
            f'from(bucket: "{self.bucket}")\n'
            f"  |> range(start: -{int(lookback_s)}s)\n"
            f'  |> filter(fn: (r) => r._measurement == "{measurement}")\n'
            f"  |> filter(fn: (r) => {field_clause})\n"
        )

    def latest(self, measurement, fields, lookback_s):
        """Newest value of each field per device: {device: {field: (time, value)}}."""
        flux = (
            self._select(measurement, fields, lookback_s)
            + "  |> last()\n"
            + '  |> keep(columns: ["_time", "_value", "_field", "device_id", "location", "hostname"])\n'
        )
        out = {}
        for row in self._query(flux):
            device = row.get("device_id") or row.get("hostname") or ""
            when = parse_time(row.get("_time", ""))
            if when is None:
                continue
            slot = out.setdefault(device, {})
            # A sensor that moved rooms has one series per location tag; keep the newest.
            if row["_field"] not in slot or slot[row["_field"]][0] < when:
                slot[row["_field"]] = (when, coerce(row.get("_value", "")))
        return out

    def series(self, measurement, fields, lookback_s, every_s):
        """Windowed means: {(device, field): [(time, value), ...]} sorted by time."""
        flux = (
            self._select(measurement, fields, lookback_s)
            + f"  |> aggregateWindow(every: {int(every_s)}s, fn: mean, createEmpty: false)\n"
            + '  |> keep(columns: ["_time", "_value", "_field", "device_id", "hostname"])\n'
        )
        out = {}
        for row in self._query(flux):
            when = parse_time(row.get("_time", ""))
            value = coerce(row.get("_value", ""))
            if when is None or not isinstance(value, float):
                continue
            device = row.get("device_id") or row.get("hostname") or ""
            out.setdefault((device, row["_field"]), []).append((when, value))
        for points in out.values():
            points.sort()
        return out

    def diagnostics(self, lookback_s, limit):
        """Most recent diagnostic events, newest first."""
        flux = (
            self._select("sensor_diagnostics", ["event_reason"], lookback_s)
            + "  |> group()\n"
            + '  |> sort(columns: ["_time"], desc: true)\n'
            + f"  |> limit(n: {int(limit)})\n"
            + '  |> keep(columns: ["_time", "_value", "device_id", "event_type"])\n'
        )
        events = []
        for row in self._query(flux):
            when = parse_time(row.get("_time", ""))
            if when is None:
                continue
            events.append({
                "t": when,
                "device": row.get("device_id", ""),
                "type": row.get("event_type", ""),
                "reason": str(row.get("_value", ""))[:200],
            })
        events.sort(key=lambda e: -e["t"])
        return events


def parse_influx_csv(text):
    """Parse InfluxDB annotated CSV into a list of dicts, one per record.

    Annotation rows start with '#'. A blank line ends a table; the first
    non-annotation row after it is that table's header.
    """
    rows = []
    header = None
    for record in csv.reader(io.StringIO(text)):
        if not record or all(cell == "" for cell in record):
            header = None
            continue
        if record[0].startswith("#"):
            continue
        if header is None:
            header = record
            continue
        rows.append(dict(zip(header, record)))
    return rows


def parse_time(value):
    """RFC 3339 timestamp -> epoch seconds (int), or None."""
    if not value:
        return None
    # Python < 3.11 cannot parse 'Z' or more than six fractional digits.
    value = re.sub(r"\.(\d{6})\d+", r".\1", value.replace("Z", "+00:00"))
    try:
        return int(datetime.fromisoformat(value).timestamp())
    except ValueError:
        return None


def coerce(value):
    try:
        number = float(value)
    except (TypeError, ValueError):
        return value
    return number if math.isfinite(number) else value


class DemoSource:
    """Synthetic but plausible data, so the page can be previewed with no database.

    One plant is dry, one is a couple of days from dry, and one sensor has been
    silent for three hours, so every state the page can show is on screen.
    """

    STEP = 5 * MINUTE

    def __init__(self, config):
        self.config = config
        self._built_at = None
        self._raw = {}
        self._lock = threading.Lock()

    def _build(self):
        now = int(time.time()) // self.STEP * self.STEP
        if self._built_at == now:
            return
        start = now - 31 * DAY
        steps = range(start, now + 1, self.STEP)
        raw = {}
        # (starting moisture, points lost per day, level at which it gets watered)
        soil = [(71, 3.2, 38), (58, 4.6, 36), (88, 2.4, 40), (64, 7.5, 42),
                (52, 1.3, 36), (80, 4.1, 36), (69, 6.8, 37)]
        for index, sensor in enumerate(self.config["sensors"]):
            level, rate, floor = soil[index % len(soil)]
            rng = random.Random(f"soil-{sensor['id']}")
            # Two plants get a scripted last watering so the demo always shows one
            # dry pot and one that is about two days from dry.
            last_watering = {1: 15.6, 6: 7.3}.get(index)
            scripted_at = None if last_watering is None else now - int(last_watering * DAY)
            silent_from = now - 3 * HOUR if index == 4 else None
            points = []
            refill = None
            for t in steps:
                # Wet soil loses water faster than soil that is nearly dry.
                level -= rate * (0.35 + level / 100) * self.STEP / DAY
                hour = t % DAY // HOUR
                due = level <= floor and 7 <= hour <= 21
                if scripted_at is not None:
                    due = (due and t < scripted_at - 6 * DAY) or 0 <= t - scripted_at < self.STEP
                if due:
                    refill = 90.0 if scripted_at is not None else rng.uniform(84, 95)
                if refill is not None:
                    level += (refill - level) * 0.6
                    if refill - level < 1:
                        refill = None
                value = level + 0.6 * math.sin(t / DAY * 2 * math.pi) + rng.gauss(0, 0.25)
                if silent_from is None or t < silent_from:
                    points.append((t, max(0.0, min(100.0, value))))
            raw[("sensor_reading", sensor["id"], "moisture")] = points
        for index, sensor in enumerate(self.config.get("climate_sensors", [])):
            rng = random.Random(f"climate-{sensor['id']}")
            temps, hums = [], []
            for t in steps:
                phase = (t % DAY) / DAY * 2 * math.pi
                temps.append((t, 69.5 - index * 2.2 + 2.8 * math.sin(phase - 2.4)
                              + 0.8 * math.sin(t / (5 * DAY)) + rng.gauss(0, 0.12)))
                hums.append((t, 41 + index * 5 - 4.5 * math.sin(phase - 2.4)
                             + 3 * math.sin(t / (3 * DAY)) + rng.gauss(0, 0.3)))
            raw[("climate_reading", sensor["id"], "temperature_f")] = temps
            raw[("climate_reading", sensor["id"], "humidity")] = hums
        rng = random.Random("pi")
        pi = {"cpu_percent": [], "cpu_temp": [], "ram_percent": [], "disk_percent": []}
        for t in steps:
            phase = (t % DAY) / DAY * 2 * math.pi
            pi["cpu_percent"].append((t, max(0.5, 5 + 2 * math.sin(phase) + rng.gauss(0, 1.2))))
            pi["cpu_temp"].append((t, 50.5 + 2.2 * math.sin(phase - 2) + rng.gauss(0, 0.3)))
            pi["ram_percent"].append((t, 31 + 1.5 * math.sin(t / (2 * DAY)) + rng.gauss(0, 0.2)))
            pi["disk_percent"].append((t, 11.4 + (t - start) / (31 * DAY) * 0.9))
        for field, points in pi.items():
            raw[("rpi_system_metrics", "soil-pi", field)] = points
        self._raw, self._built_at = raw, now

    def _matching(self, measurement, fields, lookback_s):
        with self._lock:
            self._build()
            cutoff = self._built_at - lookback_s
            for (meas, device, field), points in self._raw.items():
                if meas == measurement and field in fields:
                    yield device, field, [p for p in points if p[0] >= cutoff]

    def latest(self, measurement, fields, lookback_s):
        out = {}
        for device, field, points in self._matching(measurement, fields, lookback_s):
            if points:
                out.setdefault(device, {})[field] = points[-1]
        now = self._built_at
        extras = {}
        if measurement == "sensor_reading":
            for device, slot in out.items():
                when, moisture = slot["moisture"]
                rng = random.Random(f"rf-{device}")
                extras[device] = {"rssi": (when, float(rng.randint(-74, -48))),
                                  "raw_adc": (when, float(round(780 - moisture * 4.1)))}
        elif measurement == "climate_reading":
            for device, slot in out.items():
                when, temp_f = slot["temperature_f"]
                extras[device] = {"temperature_c": (when, (temp_f - 32) / 1.8)}
        elif measurement == "sensor_heartbeat":
            devices = [s["id"] for s in self.config["sensors"] + self.config.get("climate_sensors", [])]
            for index, device in enumerate(devices):
                rng = random.Random(f"hb-{device}")
                when = now - 3 * HOUR if index == 4 else now - rng.randint(5, 55)
                extras[device] = {
                    "uptime": (when, float(rng.randint(2, 19) * DAY + rng.randint(0, DAY))),
                    "free_heap": (when, float(rng.randint(36000, 41000))),
                    "rssi": (when, float(rng.randint(-74, -48))),
                    "fw_version": (when, "2.5.0"),
                }
        elif measurement == "rpi_system_metrics":
            extras["soil-pi"] = {"uptime_seconds": (now, 23.4 * DAY), "disk_free_gb": (now, 207.3),
                                 "disk_used_gb": (now, 27.9), "ram_used_mb": (now, 2540.0)}
        for device, slot in extras.items():
            for field, value in slot.items():
                if field in fields:
                    out.setdefault(device, {})[field] = value
        return out

    def series(self, measurement, fields, lookback_s, every_s):
        out = {}
        for device, field, points in self._matching(measurement, fields, lookback_s):
            buckets = {}
            for when, value in points:
                # Stamp each window with its end, as aggregateWindow does.
                buckets.setdefault((when // every_s + 1) * every_s, []).append(value)
            out[(device, field)] = [(t, sum(v) / len(v)) for t, v in sorted(buckets.items())]
        return out

    def diagnostics(self, lookback_s, limit):
        with self._lock:
            self._build()
            now = self._built_at
        sensors = self.config["sensors"]
        sample = [(3 * HOUR + 4 * MINUTE, 4, "wifi_disconnect", "beacon timeout"),
                  (26 * HOUR, 6, "wifi_reconnect", "reconnected after 42s"),
                  (2 * DAY + 5 * HOUR, 1, "boot", "power on"),
                  (4 * DAY + 2 * HOUR, 3, "influx_error", "write failed, queued 3 readings")]
        return [{"t": now - age, "device": sensors[i % len(sensors)]["id"], "type": kind, "reason": why}
                for age, i, kind, why in sample if age <= lookback_s][:limit]


# ─────────────────────────────────────────────────────────────────────────────
# Derived facts: waterings and the dry-out estimate
# ─────────────────────────────────────────────────────────────────────────────
def detect_waterings(points, min_rise=WATERING_MIN_RISE,
                     lookback_s=WATERING_LOOKBACK_S, merge_s=WATERING_MERGE_S):
    """Find waterings in a moisture series: [{"t", "from", "to"}], oldest first.

    A watering is a rise of at least `min_rise` points above the lowest reading
    of the preceding `lookback_s`. Rises close together are one watering. A
    rise across a gap in the data (sensor back from an outage) is not counted,
    because nothing says when it happened.
    """
    events = []
    for index in range(1, len(points)):
        when, value = points[index]
        low = None
        back = index - 1
        while back >= 0 and when - points[back][0] <= lookback_s:
            low = points[back][1] if low is None else min(low, points[back][1])
            back -= 1
        if low is None or value - low < min_rise:
            continue
        if events and when - events[-1]["t"] <= merge_s:
            events[-1]["to"] = max(events[-1]["to"], value)
        else:
            events.append({"t": when, "from": low, "to": value})
    return events


def estimate_dry(points, now, dry_below, last_watered=None):
    """Estimate how fast a pot is drying and when it crosses `dry_below`.

    Fits a straight line to the readings since the last watering (at most three
    days back, skipping the two hours in which a fresh watering settles).
    Returns {"rate": points per day (negative = drying), "days": days until dry
    or None when it is not drying}. Returns None with too little data.
    """
    start = now - 3 * DAY
    if last_watered is not None:
        start = max(start, last_watered + 2 * HOUR)
    recent = [p for p in points if p[0] >= start]
    if len(recent) < 12 or recent[-1][0] - recent[0][0] < 6 * HOUR:
        return None
    mean_t = sum(p[0] for p in recent) / len(recent)
    mean_v = sum(p[1] for p in recent) / len(recent)
    spread = sum((p[0] - mean_t) ** 2 for p in recent)
    if spread == 0:
        return None
    rate = sum((p[0] - mean_t) * (p[1] - mean_v) for p in recent) / spread * DAY
    current = recent[-1][1]
    if current < dry_below:
        days = 0.0
    elif rate <= -0.25:
        days = (current - dry_below) / -rate
    else:
        days = None
    return {"rate": round(rate, 1), "days": None if days is None else round(days, 1)}


def downsample(points, every_s):
    buckets = {}
    for when, value in points:
        buckets.setdefault(when // every_s * every_s, []).append(value)
    return [[t, round(sum(v) / len(v), 1)] for t, v in sorted(buckets.items())]


def pack(points):
    return [[t, round(v, 1)] for t, v in points]


# ─────────────────────────────────────────────────────────────────────────────
# Payloads
# ─────────────────────────────────────────────────────────────────────────────
def number(slot, field):
    value = slot.get(field, (None, None))[1]
    return round(value, 1) if isinstance(value, float) else None


def newest(*slots):
    times = [when for slot in slots for when, _ in slot.values()]
    return max(times) if times else None


def build_status(source, config, now=None, demo=False):
    now = int(now or time.time())
    readings = source.latest("sensor_reading", ["moisture", "raw_adc", "rssi"], 7 * DAY)
    climate = source.latest("climate_reading", ["temperature_f", "temperature_c", "humidity"], 7 * DAY)
    beats = source.latest("sensor_heartbeat", ["uptime", "free_heap", "rssi", "fw_version"], 7 * DAY)
    pi_fields = ["cpu_percent", "cpu_temp", "ram_percent", "disk_percent", "disk_free_gb", "uptime_seconds"]
    pi_latest = source.latest("rpi_system_metrics", pi_fields, DAY)
    trends = source.series("sensor_reading", ["moisture"], TREND_LOOKBACK_S, TREND_WINDOW_S)
    events = source.diagnostics(7 * DAY, 25)

    def device_health(device, reading):
        beat = beats.get(device, {})
        seen = newest(reading, beat)
        return {
            "last_seen": seen,
            "online": seen is not None and now - seen <= OFFLINE_AFTER_S,
            "rssi": number(beat, "rssi") if "rssi" in beat else number(reading, "rssi"),
            "uptime": number(beat, "uptime"),
            "free_heap": number(beat, "free_heap"),
            "firmware": str(beat["fw_version"][1]) if "fw_version" in beat else None,
        }

    plants = []
    for sensor in config["sensors"]:
        device = sensor["id"]
        reading = readings.get(device, {})
        thresholds = sensor.get("thresholds", {})
        low = float(thresholds.get("low", 33))
        high = float(thresholds.get("medium", 67))
        trend = trends.get((device, "moisture"), [])
        waterings = detect_waterings(trend)
        last_watered = waterings[-1]["t"] if waterings else None
        health = device_health(device, reading)
        moisture = number(reading, "moisture")
        drying = estimate_dry(trend, now, low, last_watered) if health["online"] else None
        if moisture is None:
            state = "unknown"
        elif not health["online"]:
            state = "offline"
        elif moisture < low:
            state = "dry"
        elif drying and drying["days"] is not None and drying["days"] <= 2:
            state = "soon"
        elif moisture >= high:
            state = "wet"
        else:
            state = "ok"
        plants.append({
            "id": device,
            "plant": sensor["plant"],
            "location": sensor.get("location", ""),
            "low": low,
            "high": high,
            "moisture": moisture,
            "raw_adc": number(reading, "raw_adc"),
            "measured_at": reading["moisture"][0] if "moisture" in reading else None,
            "state": state,
            "drying": drying,
            "last_watered": last_watered,
            "waterings": [{"t": w["t"], "from": round(w["from"], 1), "to": round(w["to"], 1)}
                          for w in waterings],
            "spark": downsample([p for p in trend if p[0] >= now - 7 * DAY], 2 * HOUR),
            **health,
        })

    rooms = []
    for sensor in config.get("climate_sensors", []):
        device = sensor["id"]
        reading = climate.get(device, {})
        rooms.append({
            "id": device,
            "label": sensor.get("label", device),
            "location": sensor.get("location", ""),
            "temperature_f": number(reading, "temperature_f"),
            "temperature_c": number(reading, "temperature_c"),
            "humidity": number(reading, "humidity"),
            **device_health(device, reading),
        })

    pi = None
    if pi_latest:
        host, slot = max(pi_latest.items(), key=lambda item: newest(item[1]) or 0)
        seen = newest(slot)
        pi = {"host": host, "last_seen": seen,
              "online": seen is not None and now - seen <= OFFLINE_AFTER_S}
        pi.update({field: number(slot, field) for field in pi_fields})

    devices = plants + rooms
    return {
        "generated_at": now,
        "demo": demo,
        "offline_after_s": OFFLINE_AFTER_S,
        "plants": plants,
        "climate": rooms,
        "pi": pi,
        "events": events,
        "counts": {
            "sensors": len(devices),
            "online": sum(1 for d in devices if d["online"]),
            "dry": sum(1 for p in plants if p["state"] == "dry"),
            "soon": sum(1 for p in plants if p["state"] == "soon"),
        },
    }


def build_history(source, config, range_key, now=None):
    lookback_s, every_s, _ = RANGES[range_key]
    now = int(now or time.time())
    moisture = source.series("sensor_reading", ["moisture"], lookback_s, every_s)
    climate = source.series("climate_reading", ["temperature_f", "humidity"], lookback_s, every_s)
    pi = source.series("rpi_system_metrics",
                       ["cpu_percent", "cpu_temp", "ram_percent", "disk_percent"], lookback_s, every_s)
    return {
        "generated_at": now,
        "range": range_key,
        "from": now - lookback_s,
        "to": now,
        "every_s": every_s,
        "moisture": {s["id"]: pack(moisture.get((s["id"], "moisture"), [])) for s in config["sensors"]},
        "climate": {
            s["id"]: {field: pack(climate.get((s["id"], field), []))
                      for field in ("temperature_f", "humidity")}
            for s in config.get("climate_sensors", [])
        },
        "pi": {field: pack(points) for (_, field), points in sorted(pi.items())},
    }


# ─────────────────────────────────────────────────────────────────────────────
# Cache: one builder at a time per key; a failed refresh serves the last good copy
# ─────────────────────────────────────────────────────────────────────────────
class Cache:
    def __init__(self):
        self._entries = {}
        self._locks = {}
        self._guard = threading.Lock()

    def get(self, key, ttl_s, build):
        with self._guard:
            lock = self._locks.setdefault(key, threading.Lock())
        with lock:
            entry = self._entries.get(key)
            if entry and time.monotonic() < entry[0]:
                return entry[1]
            try:
                value = build()
            except InfluxError as exc:
                if entry is None:
                    raise
                # Retry soon, but not on every request while the database is down.
                stale = dict(entry[1], stale=True, error=str(exc))
                self._entries[key] = (time.monotonic() + 15, stale)
                return stale
            self._entries[key] = (time.monotonic() + ttl_s, value)
            return value


# ─────────────────────────────────────────────────────────────────────────────
# HTTP
# ─────────────────────────────────────────────────────────────────────────────
CONTENT_TYPES = {
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".ico": "image/x-icon",
    ".webmanifest": "application/manifest+json",
}

SECURITY_HEADERS = {
    "Content-Security-Policy": "default-src 'self'; img-src 'self' data:; base-uri 'none'; "
                               "form-action 'none'; frame-ancestors 'none'",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
}


def load_static(directory):
    """Read every servable file once. Requests can only ever name one of these."""
    files = {}
    for path in sorted(directory.rglob("*")):
        if path.is_file() and path.suffix in CONTENT_TYPES:
            files["/" + path.relative_to(directory).as_posix()] = (CONTENT_TYPES[path.suffix], path.read_bytes())
    if "/index.html" in files:
        files["/"] = files["/index.html"]
    return files


class App:
    def __init__(self, source, config, static_dir=STATIC_DIR, demo=False):
        self.source = source
        self.config = config
        self.demo = demo
        self.cache = Cache()
        self.static = load_static(static_dir)

    def status(self):
        return self.cache.get("status", STATUS_CACHE_S,
                              lambda: build_status(self.source, self.config, demo=self.demo))

    def history(self, range_key):
        return self.cache.get(("history", range_key), RANGES[range_key][2],
                              lambda: build_history(self.source, self.config, range_key))


class Handler(BaseHTTPRequestHandler):
    server_version = "soil-site"
    sys_version = ""
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        self._respond(body=True)

    def do_HEAD(self):
        self._respond(body=False)

    def _respond(self, body):
        app = self.server.app
        url = urlsplit(self.path)
        try:
            if url.path == "/healthz":
                return self._send(200, "text/plain; charset=utf-8", b"ok\n", body, cache="no-store")
            if url.path == "/api/status":
                return self._json(200, app.status(), body)
            if url.path == "/api/history":
                range_key = parse_qs(url.query).get("range", [DEFAULT_RANGE])[0]
                if range_key not in RANGES:
                    return self._json(400, {"error": f"range must be one of {', '.join(RANGES)}"}, body)
                return self._json(200, app.history(range_key), body)
            if url.path in app.static:
                content_type, data = app.static[url.path]
                return self._send(200, content_type, data, body, cache="no-cache")
            return self._json(404, {"error": "not found"}, body)
        except InfluxError as exc:
            sys.stderr.write(f"soil-site: {exc}\n")
            return self._json(502, {"error": str(exc)}, body)
        except (BrokenPipeError, ConnectionResetError):
            return None
        except Exception as exc:  # noqa: BLE001 - never leak a traceback to the browser
            sys.stderr.write(f"soil-site: unhandled {type(exc).__name__}: {exc}\n")
            return self._json(500, {"error": "internal error"}, body)

    def _json(self, status, payload, body):
        data = json.dumps(payload, separators=(",", ":")).encode()
        self._send(status, "application/json; charset=utf-8", data, body, cache="no-store")

    def _send(self, status, content_type, data, body, cache):
        compress = len(data) > 1024 and "gzip" in self.headers.get("Accept-Encoding", "") \
            and not content_type.startswith("image/png")
        if compress:
            data = gzip.compress(data, compresslevel=5)
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", cache)
        self.send_header("Vary", "Accept-Encoding")
        if compress:
            self.send_header("Content-Encoding", "gzip")
        for name, value in SECURITY_HEADERS.items():
            self.send_header(name, value)
        self.end_headers()
        if body:
            self.wfile.write(data)

    def log_message(self, fmt, *args):
        if not getattr(self.server, "quiet", False):
            sys.stderr.write(f"{self.address_string()} {fmt % args}\n")


def make_server(app, host="127.0.0.1", port=0, quiet=False):
    server = ThreadingHTTPServer((host, port), Handler)
    server.daemon_threads = True
    server.app = app
    server.quiet = quiet
    return server


def load_config(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Standalone plant monitoring site.")
    parser.add_argument("--demo", action="store_true", help="serve synthetic data; no database needed")
    parser.add_argument("--host", default=os.environ.get("SITE_HOST", "0.0.0.0"))
    parser.add_argument("--port", type=int, default=int(os.environ.get("SITE_PORT", "8088")))
    parser.add_argument("--config", default=os.environ.get("SENSORS_CONFIG", str(DEFAULT_CONFIG)),
                        help="path to sensors-config.json")
    parser.add_argument("--quiet", action="store_true", help="do not log each request")
    args = parser.parse_args(argv)

    config = load_config(args.config)
    if args.demo:
        source = DemoSource(config)
    else:
        token = os.environ.get("INFLUX_TOKEN", "")
        if not token:
            parser.error("INFLUX_TOKEN is not set (use a read-only token), or pass --demo")
        source = InfluxSource(
            os.environ.get("INFLUX_URL", "http://localhost:8086"),
            token,
            os.environ.get("INFLUX_ORG", "soil-monitoring"),
            os.environ.get("INFLUX_BUCKET", config.get("grafana", {}).get("bucket", "sensor-readings")),
        )

    server = make_server(App(source, config, demo=args.demo), args.host, args.port, args.quiet)
    mode = "demo data" if args.demo else "InfluxDB"
    print(f"soil-site listening on http://{args.host}:{server.server_address[1]} ({mode})", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
