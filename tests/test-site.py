#!/usr/bin/env python3
"""Tests for the standalone monitoring site (site/server.py).

Runs the real server against a fake InfluxDB on a loopback port. No network,
no Pi, standard library only:

    ./tests/test-site.py
"""

import importlib.util
import json
import re
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("soil_site", REPO / "site" / "server.py")
site = importlib.util.module_from_spec(spec)
spec.loader.exec_module(site)

TOKEN = "test-token-not-a-real-credential"
MINUTE, HOUR, DAY = 60, 3600, 86400

CONFIG = {
    "sensors": [
        {"id": "sensor-1", "plant": "Fern", "location": "living-room", "ip": "192.168.99.110",
         "mac": "68:c6:3a:f6:b3:ae", "thresholds": {"low": 33, "medium": 67}},
        {"id": "sensor-2", "plant": "Cactus", "location": "bed-room", "ip": "192.168.99.149",
         "mac": "48:3f:da:19:c0:86", "thresholds": {"low": 33, "medium": 67}},
        {"id": "sensor-3", "plant": "Basil", "location": "kitchen", "ip": "192.168.99.70",
         "mac": "40:91:51:4f:d9:97", "thresholds": {"low": 33, "medium": 67}},
    ],
    "climate_sensors": [
        {"id": "sensor-8", "label": "Living Room Climate", "location": "living-room",
         "ip": "192.168.99.182", "mac": "48:55:19:e6:6c:af"},
    ],
    "grafana": {"bucket": "sensor-readings"},
}


def rfc3339(epoch):
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(epoch)) + ".123456789Z"


class FakeInflux:
    """Answers the Flux shapes the site emits, in InfluxDB's annotated CSV."""

    def __init__(self):
        self.now = int(time.time())
        self.queries = []
        self.headers = []
        self.fail = False
        # Fern: healthy, watered two days ago. Cactus: dry. Basil: silent for 2 hours.
        self.soil = {"sensor-1": (62.0, 2 * MINUTE), "sensor-2": (21.5, 3 * MINUTE), "sensor-3": (55.0, 2 * HOUR)}

    def trend(self, device, start, every):
        points = []
        for t in range(start - start % every + every, self.now + 1, every):
            age = self.now - t
            if device == "sensor-1":
                value = 85.0 - (2 * DAY - age) / DAY * 11.5 if age <= 2 * DAY else 40.0 + (age - 2 * DAY) / DAY * 2
            elif device == "sensor-2":
                value = 21.5 + age / DAY * 2.0
            else:
                if age < 2 * HOUR:
                    continue
                value = 55.0 + age / DAY
            points.append((t, value))
        return points

    def answer(self, flux):
        start = self.now - int(re.search(r"range\(start: -(\d+)s\)", flux).group(1))
        measurement = re.search(r'_measurement == "(\w+)"', flux).group(1)
        fields = re.findall(r'_field == "(\w+)"', flux)
        tables = []
        if measurement == "sensor_diagnostics":
            tables.append((["_time", "_value", "device_id", "event_type"],
                           [[rfc3339(self.now - HOUR), "beacon timeout", "sensor-3", "wifi_disconnect"]]))
        elif "aggregateWindow" in flux:
            every = int(re.search(r"every: (\d+)s", flux).group(1))
            if measurement == "sensor_reading":
                for device in self.soil:
                    rows = [[rfc3339(t), f"{v:.3f}", "moisture", device] for t, v in self.trend(device, start, every)]
                    tables.append((["_time", "_value", "_field", "device_id"], rows))
            elif measurement == "climate_reading":
                for field in fields:
                    rows = [[rfc3339(t), "70.5", field, "sensor-8"] for t in range(self.now - HOUR, self.now, every)]
                    tables.append((["_time", "_value", "_field", "device_id"], rows))
            else:
                rows = [[rfc3339(self.now - 60), "51.2", "cpu_temp", "soil-pi"]]
                tables.append((["_time", "_value", "_field", "hostname"], rows))
        elif measurement == "sensor_reading":
            for device, (value, age) in self.soil.items():
                place = CONFIG["sensors"][int(device[-1]) - 1]["location"]
                tables.append((["_time", "_value", "_field", "device_id", "location"],
                               [[rfc3339(self.now - age), str(value), "moisture", device, place]]))
            # sensor-1 used to live in another room: an older series with a different tag.
            tables.append((["_time", "_value", "_field", "device_id", "location"],
                           [[rfc3339(self.now - 3 * DAY), "11.0", "moisture", "sensor-1", "bed-room"]]))
        elif measurement == "climate_reading":
            tables.append((["_time", "_value", "_field", "device_id", "location"],
                           [[rfc3339(self.now - 60), "70.5", "temperature_f", "sensor-8", "living-room"],
                            [rfc3339(self.now - 60), "44.0", "humidity", "sensor-8", "living-room"]]))
        elif measurement == "sensor_heartbeat":
            for device in ("sensor-1", "sensor-2", "sensor-8"):
                tables.append((["_time", "_value", "_field", "device_id", "location"],
                               [[rfc3339(self.now - 30), "2.5.0", "fw_version", device, "x"],
                                [rfc3339(self.now - 30), "-61", "rssi", device, "x"]]))
        elif measurement == "rpi_system_metrics":
            tables.append((["_time", "_value", "_field", "hostname"],
                           [[rfc3339(self.now - 45), "51.2", "cpu_temp", "soil-pi"]]))
        out = []
        for index, (header, rows) in enumerate(tables):
            out.append("#datatype,string,long," + ",".join("string" for _ in header))
            out.append("#group,false,false," + ",".join("false" for _ in header))
            out.append("#default,_result,," + ",".join("" for _ in header))
            out.append(",result,table," + ",".join(header))
            out.extend(f",_result,{index}," + ",".join(row) for row in rows)
            out.append("")
        return "\r\n".join(out) + "\r\n"

    def start(self):
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                flux = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
                fake.queries.append(flux)
                fake.headers.append(dict(self.headers))
                if fake.fail:
                    body, status = b'{"code":"unauthorized","message":"token ' + TOKEN.encode() + b'"}', 401
                else:
                    body, status = fake.answer(flux).encode(), 200
                self.send_response(status)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        return f"http://127.0.0.1:{self.server.server_address[1]}"


def get(base, path):
    try:
        with urllib.request.urlopen(base + path, timeout=10) as response:
            return response.status, dict(response.headers), response.read()
    except urllib.error.HTTPError as exc:
        return exc.code, dict(exc.headers), exc.read()


class DerivedFacts(unittest.TestCase):
    def series(self, values, step=15 * MINUTE, start=1_000_000):
        return [(start + i * step, v) for i, v in enumerate(values)]

    def test_csv_tables_with_different_headers(self):
        text = ("#datatype,string,long,dateTime:RFC3339,double\r\n,result,table,_time,_value\r\n"
                ",_result,0,2026-12-01T00:00:00Z,1.5\r\n\r\n"
                "#datatype,string,long,string\r\n,result,table,device_id\r\n,_result,1,sensor-1\r\n")
        rows = site.parse_influx_csv(text)
        self.assertEqual([r.get("_value") for r in rows], ["1.5", None])
        self.assertEqual(rows[1]["device_id"], "sensor-1")

    def test_nanosecond_timestamps(self):
        self.assertEqual(site.parse_time("2026-12-01T00:00:10.123456789Z"), site.parse_time("2026-12-01T00:00:10Z"))
        self.assertIsNone(site.parse_time("not a time"))

    def test_slow_drying_is_not_a_watering(self):
        self.assertEqual(site.detect_waterings(self.series([80 - i * 0.1 for i in range(200)])), [])

    def test_small_bumps_are_not_waterings(self):
        self.assertEqual(site.detect_waterings(self.series([50, 53, 49, 55, 50, 56, 51])), [])

    def test_one_watering_spread_over_several_readings(self):
        events = site.detect_waterings(self.series([40, 40, 39, 55, 78, 90, 89, 88]))
        self.assertEqual(len(events), 1)
        self.assertEqual((events[0]["from"], events[0]["to"]), (39, 90))

    def test_two_waterings_days_apart(self):
        values = [40] * 5 + [90] + [90 - i * 0.2 for i in range(300)] + [88]
        self.assertEqual(len(site.detect_waterings(self.series(values))), 2)

    def test_rise_across_an_outage_is_not_counted(self):
        points = self.series([40, 40, 40]) + [(1_000_000 + 2 * DAY, 90.0), (1_000_000 + 2 * DAY + 900, 90.0)]
        self.assertEqual(site.detect_waterings(points), [])

    def test_dry_estimate(self):
        now = 2_000_000
        falling = [(now - i * 900, 53 + i * 900 / DAY * 5) for i in range(200)][::-1]
        estimate = site.estimate_dry(falling, now, 33)
        self.assertAlmostEqual(estimate["rate"], -5.0, places=1)
        self.assertAlmostEqual(estimate["days"], 4.0, places=1)
        rising = [(t, 100 - v) for t, v in falling]
        self.assertIsNone(site.estimate_dry(rising, now, 33)["days"])
        self.assertEqual(site.estimate_dry([(t, v - 30) for t, v in falling], now, 33)["days"], 0.0)
        self.assertIsNone(site.estimate_dry(falling[-5:], now, 33))

    def test_dry_estimate_ignores_readings_before_the_last_watering(self):
        now = 2_000_000
        watered = now - DAY
        points = [(now - i * 900, 30.0 if now - i * 900 < watered else 0) for i in range(280)][::-1]
        points = [(t, 90 - (t - watered) / DAY * 4 if t >= watered else v) for t, v in points]
        self.assertAlmostEqual(site.estimate_dry(points, now, 33, watered)["rate"], -4.0, places=1)


class AgainstFakeInflux(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.influx = FakeInflux()
        source = site.InfluxSource(cls.influx.start(), TOKEN, "soil-monitoring", "sensor-readings", timeout=5)
        cls.app = site.App(source, CONFIG)
        cls.server = site.make_server(cls.app, quiet=True)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.base = f"http://127.0.0.1:{cls.server.server_address[1]}"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.influx.server.shutdown()

    def setUp(self):
        self.influx.fail = False
        self.app.cache = site.Cache()

    def status(self):
        code, _, body = get(self.base, "/api/status")
        self.assertEqual(code, 200)
        return json.loads(body)

    def test_plant_states(self):
        plants = {p["id"]: p for p in self.status()["plants"]}
        self.assertEqual(plants["sensor-1"]["state"], "ok")
        self.assertEqual(plants["sensor-2"]["state"], "dry")
        self.assertEqual(plants["sensor-3"]["state"], "offline")
        self.assertEqual(plants["sensor-3"]["moisture"], 55.0, "an offline sensor still shows its last reading")

    def test_newest_reading_wins_when_a_sensor_changed_rooms(self):
        fern = self.status()["plants"][0]
        self.assertEqual(fern["moisture"], 62.0)

    def test_watering_and_estimate_reach_the_page(self):
        status = self.status()
        fern = status["plants"][0]
        self.assertEqual(len(fern["waterings"]), 1)
        self.assertAlmostEqual(fern["last_watered"], self.influx.now - 2 * DAY, delta=HOUR)
        self.assertLess(fern["drying"]["rate"], -8)
        self.assertEqual(status["counts"], {"sensors": 4, "online": 3, "dry": 1, "soon": 0})
        self.assertEqual(status["climate"][0]["temperature_f"], 70.5)
        self.assertEqual(status["climate"][0]["firmware"], "2.5.0")
        self.assertEqual(status["pi"]["cpu_temp"], 51.2)
        self.assertEqual(status["events"][0]["type"], "wifi_disconnect")

    def test_history(self):
        code, _, body = get(self.base, "/api/history?range=7d")
        self.assertEqual(code, 200)
        history = json.loads(body)
        self.assertEqual(history["every_s"], 30 * MINUTE)
        self.assertGreater(len(history["moisture"]["sensor-1"]), 300)
        self.assertEqual(set(history["climate"]["sensor-8"]), {"temperature_f", "humidity"})
        times = [p[0] for p in history["moisture"]["sensor-1"]]
        self.assertEqual(times, sorted(times))

    def test_range_is_a_whitelist_and_never_reaches_flux(self):
        before = len(self.influx.queries)
        for bad in ("1y", "7d%22)%20%7C%3E%20drop()", "7d;", "-1"):
            code, _, body = get(self.base, f"/api/history?range={bad}")
            self.assertEqual(code, 400, bad)
            self.assertIn("range must be one of", json.loads(body)["error"])
        self.assertEqual(len(self.influx.queries), before)

    def test_token_goes_to_influx_only(self):
        pages = [get(self.base, path)[2] for path in ("/api/status", "/api/history?range=24h", "/", "/app.js")]
        self.assertEqual(self.influx.headers[-1]["Authorization"], f"Token {TOKEN}")
        for body in pages:
            self.assertNotIn(TOKEN.encode(), body)

    def test_no_addresses_leave_the_config(self):
        text = get(self.base, "/api/status")[2].decode() + get(self.base, "/api/history?range=24h")[2].decode()
        for sensor in CONFIG["sensors"] + CONFIG["climate_sensors"]:
            self.assertNotIn(sensor["ip"], text)
            self.assertNotIn(sensor["mac"], text)

    def test_responses_are_cached(self):
        self.status()
        asked = len(self.influx.queries)
        self.status()
        self.assertEqual(len(self.influx.queries), asked)

    def test_database_down_without_a_cached_copy(self):
        self.influx.fail = True
        code, _, body = get(self.base, "/api/status")
        self.assertEqual(code, 502)
        self.assertEqual(json.loads(body), {"error": "InfluxDB answered HTTP 401"})
        self.assertNotIn(TOKEN.encode(), body)

    def test_database_down_serves_the_last_good_copy(self):
        ttl, site.STATUS_CACHE_S = site.STATUS_CACHE_S, 0
        try:
            good = self.status()
            self.influx.fail = True
            stale = self.status()
        finally:
            site.STATUS_CACHE_S = ttl
        self.assertTrue(stale["stale"])
        self.assertEqual(stale["plants"], good["plants"])
        self.assertNotIn("stale", good)

    def test_static_files_and_headers(self):
        code, headers, body = get(self.base, "/")
        self.assertEqual(code, 200)
        self.assertIn(b"<title>Plant monitor</title>", body)
        self.assertIn("default-src 'self'", headers["Content-Security-Policy"])
        self.assertEqual(headers["X-Content-Type-Options"], "nosniff")
        for path in ("/app.js", "/style.css", "/favicon.svg", "/favicon.ico", "/apple-touch-icon.png", "/theme.js", "/healthz"):
            self.assertEqual(get(self.base, path)[0], 200, path)

    def test_only_files_in_static_are_served(self):
        for path in ("/server.py", "/../server.py", "/..%2fserver.py", "/static/../server.py",
                     "/%2e%2e/sensors-config.json", "//etc/passwd", "/soil-site.env.example"):
            self.assertEqual(get(self.base, path)[0], 404, path)

    def test_page_has_no_external_requests_or_inline_script(self):
        html = (REPO / "site" / "static" / "index.html").read_text()
        self.assertNotRegex(html, r"https?://")
        self.assertNotRegex(html, r"<script(?![^>]*\bsrc=)")
        self.assertNotRegex(html, r"\son\w+=|\sstyle=")
        self.assertNotIn("innerHTML", (REPO / "site" / "static" / "app.js").read_text())

    def test_theme_toggle_is_wired_and_both_dark_palettes_match(self):
        static = REPO / "site" / "static"
        html = (static / "index.html").read_text()
        # The saved theme has to apply before the stylesheet paints anything.
        self.assertLess(html.index('<script src="theme.js">'), html.index('<link rel="stylesheet"'))
        self.assertIn('id="theme-toggle"', html)
        self.assertNotIn("innerHTML", (static / "theme.js").read_text())
        # Dark is written twice: for a device set to dark, and for the toggle.
        css = (static / "style.css").read_text()
        by_device = re.search(r':root:not\(\[data-theme="light"\]\) \{(.*?)\}', css, re.S).group(1)
        by_toggle = re.search(r':root\[data-theme="dark"\] \{(.*?)\}', css, re.S).group(1)
        self.assertEqual(by_device.split(), by_toggle.split())
        self.assertIn("--page:", by_toggle)

    def test_queries_only_use_what_the_schema_says_is_written(self):
        get(self.base, "/api/status")
        get(self.base, "/api/history?range=24h")
        schema = json.loads((REPO / "influx-schema.json").read_text())["measurements"]
        self.assertGreaterEqual(len(self.influx.queries), 9)
        for flux in self.influx.queries:
            measurement = re.search(r'_measurement == "(\w+)"', flux).group(1)
            self.assertIn(measurement, schema)
            for field in re.findall(r'_field == "(\w+)"', flux):
                self.assertIn(field, schema[measurement]["fields"], f"{measurement}.{field}")
            for column in re.findall(r'"(\w+)"', flux.split("keep(columns:")[1]):
                known = schema[measurement]["tags"] + ["_time", "_value", "_field", "device_id", "location", "hostname"]
                self.assertIn(column, known)


class Demo(unittest.TestCase):
    def test_demo_shows_every_state(self):
        config = json.loads((REPO / "sensors-config.json").read_text())
        source = site.DemoSource(config)
        status = site.build_status(source, config, demo=True)
        states = {p["state"] for p in status["plants"]}
        self.assertLessEqual({"dry", "soon", "offline"}, states)
        self.assertTrue(status["demo"])
        history = site.build_history(source, config, "30d")
        self.assertEqual(set(history["moisture"]), {s["id"] for s in config["sensors"]})

    def test_bucket_name_cannot_carry_flux(self):
        with self.assertRaises(ValueError):
            site.InfluxSource("http://localhost:8086", TOKEN, "soil-monitoring", 'x") |> drop(')


if __name__ == "__main__":
    unittest.main(verbosity=1)
