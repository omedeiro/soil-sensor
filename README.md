# 🌱 Soil Moisture Monitoring System

A production-grade, multi-sensor soil moisture monitoring system built with **ESP8266** microcontrollers, **InfluxDB**, and **Grafana**, hosted on a **Raspberry Pi 5**.

Each soil sensor reads moisture every 5 minutes and posts data to a central time-series database. Dedicated **DHT22 climate sensors** also report ambient temperature and humidity from multiple rooms. A live Grafana dashboard visualizes all sensors simultaneously.

---

## 📊 Live Dashboard Access

**Public Dashboard** (no login required):

🌐 **https://soil.owenmedeiros.com** — the standalone monitoring site ([`site/`](site/README.md)): what needs water, moisture history, waterings, room climate and system health

**Local Network Access:**
- http://10.128.198.28:8088 — the same site on the local network
- http://10.128.198.28:3000 — Grafana, with admin login for editing dashboards (local network only since 2026-12-25)

> **Note:** The public site is read-only. Grafana is no longer exposed publicly.

---

## Architecture

```
[Capacitive Sensor] ──► [ESP8266 NodeMCU]
                               │  WiFi (WPA2)
                               ▼
                    [Raspberry Pi 5 Server]
                    ├── InfluxDB 2.x  (:8086)
                    ├── Grafana       (:3000, local network)
                    ├── Monitoring site (:8088)
                    └── Cloudflare Tunnel
                              │
                              ▼
                    https://soil.owenmedeiros.com
```

---

## Features

### ESP8266 Firmware
- **Multi-sensor support** — unlimited ESP8266 sensors, each identified by `DEVICE_ID`
- **Soil or climate boards** — compile-time `DEVICE_TYPE` switch selects a capacitive soil probe (A0) or a **DHT22/AM2302** ambient temperature + humidity sensor (writes the `climate_reading` measurement)
- **WiFi stability** — scan-before-connect, exponential backoff reconnect (5s→60s), max TX power
- **Offline queue** — up to 144 readings (12 hours) buffered in RAM when WiFi or InfluxDB is unavailable, replayed with their original timestamps
- **Hardware watchdog** — 8-second ESP8266 hardware watchdog prevents infinite loops
- **OTA updates** — flash firmware remotely via WiFi (no USB cable needed)
- **Heartbeat telemetry** — 60-second heartbeat with uptime, free heap, WiFi RSSI, queue status
- **Diagnostic events** — crash detection, WiFi events, InfluxDB errors tracked in dedicated measurement
- **NTP timestamps** — every reading is UTC-timestamped
- **Boot diagnostics** — device ID, MAC address, crash reason printed on every boot

### Raspberry Pi Server
- **InfluxDB 2.x backend** — time-series storage on USB drive, 365-day retention
- **Grafana dashboards (8 total)** — soil moisture with **Pi uptime panel** plus **ambient temperature/humidity panels**, sensor details, system health, alerts, mobile view, Pi health
- **Cloudflare Tunnel** — public HTTPS access via `soil.owenmedeiros.com` (anonymous read-only viewing)
- **Enhanced logging system** — boot tracking, filesystem corruption detection, Grafana failure logging, log rotation
- **Anonymous access** — view-only Grafana dashboards without login (Viewer role)
- **System metrics** — CPU, RAM, disk, temperature monitoring via Python collector (60s interval)
- **Automated backups** — nightly Pi backup with a tested restore, an off-device copy (restic) and a dead-man heartbeat
- **Health monitoring** — auto-restart InfluxDB/Grafana on failure (3 failures in 10 min triggers reboot)

---

## Project Structure

```
soil-sensor/
├── sensors-config.json           # ← Centralized sensor configuration (single source of truth)
├── influx-schema.json            # ← InfluxDB measurements/tags/fields, as written by the code
├── AGENTS.md                     # Agent instructions & technical reference
├── README.md                     # This file
├── .github/workflows/ci.yml      # CI: dashboards, shell/python, backup and restore, secrets, gitleaks, firmware build
├── .gitleaks.toml                # gitleaks rules and placeholder allowlist
├── scripts/                      # Dashboard generation & deployment tools
│   ├── generate-dashboard.py     # Auto-generate Grafana dashboard from config
│   ├── validate-config.py        # Validate sensors-config.json before generation
│   ├── check-no-data-panels.py   # Static "No Data" panel check (runs in CI)
│   ├── check-secrets.sh          # Committed-secret scan (runs in CI)
│   ├── lib/grafana-auth.sh       # Grafana login for scripts: environment or panel-health.env, no default
│   ├── run-ci-checks.sh          # Run every CI check locally
│   ├── upload-dashboard-to-pi.sh # Deploy dashboard to Grafana on Pi
│   ├── bump-version.sh           # Version bump automation
│   ├── check-grafana-panels.py   # Panel health checker (live, runs on the Pi)
│   ├── debug-grafana-query.sh    # Query debugger for "No Data" panels
│   └── repair-grafana-panels.sh  # Automated panel repair
├── firmware/                     # ESP8266 PlatformIO firmware
│   ├── platformio.ini
│   ├── flash-fleet.sh            # Flash one sensor or the fleet (OTA or USB): checks the board's MAC, confirms the new build
│   ├── flash-when-ready.sh       # Wait for a hung board to recover, then flash-fleet.sh it
│   ├── validate-config.sh        # Pre-flash check of config.h and secrets.h
│   ├── lib/sensor_core/          # Hardware-independent logic: line protocol, offline queue, clock, calibration
│   ├── test/                     # Host unit tests for sensor_core (pio test -e native)
│   └── src/
│       ├── config.h              # ← Edit this per sensor
│       ├── main.cpp
│       ├── sensor.h/.cpp         # ADC driver & moisture %
│       ├── dht_sensor.h/.cpp     # DHT22 temperature/humidity driver
│       ├── wifi_manager.h/.cpp   # WiFi connect, scan, retry
│       ├── wifi_stability.h/.cpp # Reconnect watchdog, exponential backoff
│       ├── database_client.h/.cpp# InfluxDB line protocol HTTP POST
│       ├── heartbeat.h/.cpp      # 60s health telemetry
│       ├── diagnostics.h/.cpp    # Event tracking (crash, WiFi, errors)
│       ├── data_logger.h/.cpp    # In-RAM ring buffer
│       └── web_server.h/.cpp     # Local HTTP server (optional)
├── site/                         # Standalone monitoring site (no Grafana needed), see site/README.md
│   ├── server.py                 # Reads InfluxDB with fixed queries, serves the page and a small JSON API
│   ├── static/                   # The page: plants, history, waterings, climate, system
│   └── install.sh                # Run it on the Pi as a user-level service (no sudo)
├── grafana-dashboards/
│   ├── soil-moisture-main.json   # Main overview, status card + trace per plant (auto-generated, don't edit)
│   ├── sensor-explorer.json      # Sensor dropdown + dependent panels (auto-generated, don't edit)
│   ├── sensor-details.json       # Individual sensor deep-dive
│   ├── watering-history.json     # Watering event detection & visualization
│   ├── system-health.json        # ESP8266 diagnostics & events
│   ├── alerts-overview.json      # Critical alerts & notifications
│   ├── mobile-summary.json       # Mobile-optimized view
│   ├── rpi-health.json           # Raspberry Pi system metrics
│   ├── import-all-dashboards.sh  # Bulk import to Grafana
│   ├── deploy-watering-dashboard.sh
│   └── README.md                 # Dashboard installation guide
├── rpi-setup/
│   ├── install.sh                # Full Pi setup script (InfluxDB + Grafana)
│   ├── install-cloudflare-tunnel.sh  # Cloudflare Tunnel installer
│   ├── install-logging.sh        # Enhanced logging system installer
│   ├── install-panel-health-monitor.sh  # Panel health monitoring
│   ├── install-health-timers.sh         # Sensor-down, system-down and low-moisture alerts (Slack)
│   ├── remove-legacy-monitors.sh        # Removes retired monitors that are still installed on the Pi
│   ├── configure-grafana-anonymous.sh   # Anonymous viewing setup
│   ├── LOGGING_README.md         # Logging documentation
│   ├── scripts/
│   │   ├── sensor-backup.sh      # Nightly backup: InfluxDB, Grafana, config, off-device copy
│   │   ├── restore-influxdb.sh   # List, verify and restore those backups
│   │   ├── startup-logger.sh
│   │   └── system-metrics-collector.py
│   └── systemd/                  # Service files for Pi services
├── hardware/                     # Wiring diagrams & BOM
│   ├── BOM.md
│   ├── D1_MINI.md               # D1 mini wiring + housing
│   └── SCHEMATIC.md
├── tests/                        # Integration tests
│   ├── test_influx_write.sh
│   ├── test-watering-detection.sh
│   ├── test-no-data-checker.sh   # Self-test for the "No Data" checker
│   ├── no-data-allowlist.json    # Documented suppressions for that checker
│   └── fixtures/no-data/         # Fixture dashboards it runs against
└── docs/                         # Documentation
    ├── CHANGELOG.md
    ├── README.md                 # WiFi stability, Grafana Cloud, InfluxDB notes
    ├── reference/QUICK_REFERENCE.md
    ├── guides/TROUBLESHOOTING_NO_DATA.md
    └── archive/                  # Historical records & reports
```

---

## Hardware

### Components (per sensor)

| Component | Notes |
|-----------|-------|
| ESP8266 NodeMCU v2 | Any ESP8266 board with ADC works |
| Capacitive Soil Moisture Sensor v1.2 | Do **not** use resistive sensors |
| Micro-USB cable + 5V charger | For deployment power |
| Jumper wires (F-F) | 3 wires |

### Wiring

```
Sensor VCC  ──► ESP8266 3V3
Sensor GND  ──► ESP8266 GND
Sensor AOUT ──► ESP8266 A0
```

> ⚠️ Use **3.3V** power — not 5V. The ESP8266 ADC max input is 1.0V (NodeMCU has a built-in voltage divider).

---

## Raspberry Pi Setup

### Requirements

- Raspberry Pi 5 (4 GB+ RAM recommended)
- Raspberry Pi OS Trixie (Debian 13) 64-bit
- 256 GB USB drive (for InfluxDB + Grafana data)

### Install

```bash
git clone https://github.com/omedeiro/soil-sensor.git
cd soil-sensor/rpi-setup
sudo ./install.sh
```

The script installs and configures:
- InfluxDB 2.7.12 (pinned — v2.9+ has ARM64 Flux query issues)
- Grafana (latest stable)
- systemd services for auto-start, health monitoring, and daily backups
- UFW firewall (ports 22, 8086, 3000)
- Static IP via NetworkManager

### After Install

1. **Configure InfluxDB** at `http://<pi-ip>:8086`
   - Create org: `soil-monitoring`
   - Create bucket: `sensor-readings` (365-day retention)
   - Generate write token for ESP8266 sensors
   - Generate read token for Grafana

2. **Configure Grafana** at `http://<pi-ip>:3000`
   - Login: `admin` / `admin` (change on first login)
   - Add InfluxDB datasource (Flux mode, URL: `http://localhost:8086`)
   - Copy dashboards to `/mnt/sensor-data/grafana/dashboards/` (auto-provisioned)
   - Or import manually via UI from `grafana-dashboards/*.json`

3. **Enable anonymous access and public URL** (optional, for read-only public viewing)
   ```bash
   cd rpi-setup
   ./install-cloudflare-tunnel.sh      # Set up public HTTPS access
   ./configure-grafana-anonymous.sh    # Enable anonymous viewing
   ```
   Dashboards will be viewable at `https://soil.owenmedeiros.com` (replace with your domain)

---

## Firmware Setup

### Prerequisites

- [PlatformIO](https://platformio.org/) (VS Code extension or CLI)
- USB-to-serial driver for your board (CP2102 or CH340)

### Configure secrets (`firmware/src/secrets.h`)

WiFi credentials and the InfluxDB write token are **not** stored in git. Copy the
template and fill in your real values:

```bash
cp firmware/src/secrets.h.example firmware/src/secrets.h
# then edit firmware/src/secrets.h
```

```cpp
#define WIFI_SSID     "YOUR_WIFI_SSID"
#define WIFI_PASSWORD "YOUR_WIFI_PASSWORD"
#define INFLUX_TOKEN  "YOUR_INFLUXDB_WRITE_TOKEN"   // needs WRITE on sensor-readings
```

`secrets.h` is gitignored — never commit it. `config.h` includes it automatically.

### Configure `firmware/src/config.h`

Change these two lines per sensor before flashing:

```cpp
#define DEVICE_ID        "sensor-1"     // unique per sensor
#define DEVICE_LOCATION  "living-room"  // human-readable location
```

Full settings reference:

| Setting | Default | Description |
|---------|---------|-------------|
| `WIFI_SSID` | — | Your 2.4 GHz WiFi network name (**in `secrets.h`**) |
| `WIFI_PASSWORD` | — | WiFi password (**in `secrets.h`**) |
| `INFLUX_TOKEN` | — | InfluxDB write token (**in `secrets.h`**) |
| `WIFI_CONNECT_TIMEOUT` | `90` | Seconds to wait for connection |
| `DB_SERVER_URL` | — | `http://<pi-ip>:8086/api/v2/write` |
| `INFLUX_ORG` | `soil-monitoring` | InfluxDB organisation |
| `INFLUX_BUCKET` | `sensor-readings` | InfluxDB bucket |
| `DEVICE_ID` | `sensor-1` | **Change per sensor** |
| `DEVICE_LOCATION` | `test-bench` | **Change per sensor** |
| `SENSOR_AIR_VALUE` | `780` | Raw ADC in open air (calibrate!) |
| `SENSOR_WATER_VALUE` | `360` | Raw ADC submerged in water (calibrate!) |
| `READ_INTERVAL_MS` | `300000` | Posting interval (5 min) |

### Build & Flash

```bash
cd firmware
pio run --target upload --upload-port /dev/cu.usbserial-XXXX
pio device monitor --port /dev/cu.usbserial-XXXX --baud 115200
```

> ⚠️ Close the serial monitor before uploading — they share the same port.

### Expected Boot Output

```
═══════════════════════════════════════
  🌱  Soil Moisture Monitoring System
     InfluxDB + WiFi Stability v2.1.0
  Device: sensor-1  (bed-room)
  MAC:    68:C6:3A:F6:B3:AE
═══════════════════════════════════════
✅ Clean boot (no crashes detected)
[WiFi] Scanning for networks...
  Found: YourNetwork (-53 dBm)
[WiFi] Attempt 1/3 connecting to YourNetwork
[WiFi] ✓ Connected! IP: 192.168.x.x, RSSI: -45 dBm (excellent)
[NTP] Time synced
[DB] Using InfluxDB: http://10.128.198.28:8086
[DB] ✓ Posted to InfluxDB (HTTP 204): sensor-1 @ 62.4%
[Heartbeat] ✓ Posted (uptime: 8s, heap: 38KB, queue: 0/20)
Setup complete. Uptime: 8 s
```

### Adding a New Sensor

**Quick Method (Recommended):**

1. Edit `sensors-config.json` to add the new sensor:
   ```json
   {
     "id": "sensor-8",
     "plant": "Snake Plant",
     "location": "office",
     "ip": "192.168.99.XXX",
     "mac": "XX:XX:XX:XX:XX:XX",
     "color": "#00FF00",
     "thresholds": {"low": 33, "medium": 67},
     "colorSteps": [...]
   }
   ```
2. Generate and upload the dashboard:
   ```bash
   ./scripts/generate-dashboard.py
   ./scripts/upload-dashboard-to-pi.sh
   ```
3. Edit `firmware/src/config.h` with matching `DEVICE_ID` and `DEVICE_LOCATION`
4. Upload firmware to the new ESP8266

See **[QUICK_REFERENCE.md](docs/reference/QUICK_REFERENCE.md)** for detailed sensor management guide.

**Manual Method:**

1. Edit `config.h`: set a unique `DEVICE_ID` and `DEVICE_LOCATION`
2. Upload firmware to the new board via USB or OTA
3. The sensor appears automatically in the Grafana **Sensor** dropdown

### OTA (Over-The-Air) Firmware Updates

After the first USB flash, you can update sensors remotely:

```bash
# From firmware/ directory
pio run --target upload --upload-port <sensor-ip>
# Password: OTA_PASSWORD from firmware/src/secrets.h (gitignored)
```

Find sensor IPs in Grafana or via router DHCP leases.

---

## Sensor Calibration

The ESP8266 ADC is 10-bit (0–1023). Capacitive sensors read **high when dry** and **low when wet**.

1. **Air value**: Hold sensor in open air → read `raw=XXX` from serial → set `SENSOR_AIR_VALUE`
2. **Water value**: Submerge probe tip in water → read `raw=XXX` → set `SENSOR_WATER_VALUE`
3. Reflash with updated values

---

## Grafana Dashboards

### Dashboard Suite (8 dashboards)

| Dashboard | Tags | Description |
|-----------|------|-------------|
| **Soil Moisture Main** | overview, sensors | Main overview: status bar, one full-width moisture trace per plant, ambient climate. No dropdown |
| **Sensor Explorer** | overview, sensors, explorer | Sensor dropdown plus the panels that filter on it: current levels, moisture trends, raw ADC |
| **Sensor Details** | sensors, diagnostics | Individual sensor deep-dive with uptime, heap, WiFi |
| **System Health** | diagnostics, system | ESP8266 diagnostic events, WiFi stability, critical events |
| **Alerts Overview** | alerts, monitoring | Critical alerts, watering needed, sensor offline detection |
| **Mobile Summary** | mobile, overview | Mobile-optimized quick view |
| **Raspberry Pi Health** | system, server | Pi CPU, RAM, disk, temperature monitoring |

### Features
- **Centralized configuration** — `sensors-config.json` manages all sensor info, colors, and labels
- **Auto-generated dashboards** — Run `./scripts/generate-dashboard.py` to regenerate `soil-moisture-main.json` and `sensor-explorer.json` from config
- **High-contrast colors** — Each sensor has a unique color for easy identification
- **Moisture gradients** — Dark to bright within each color family (0% dry → 100% wet)
- **Plant name labels** — "Rubber Tree", "Monstera" (no "sensor-1" IDs in display)
- **Dropdown filtering** — Select individual sensors or view all at once (Sensor Explorer / Sensor Details)
- **Location filtering** — 'backyard' location filtered out from all dashboards
- **Time-adaptive** — Panel titles adjust to selected time window (no hardcoded "24h")
- **Anonymous access** — View dashboards without login (optional, Viewer role)
- **Auto-refresh** — 5-minute refresh, 10-second dashboard provisioning reload

### Import Dashboards

**Automated (via provisioning):**
```bash
# Copy to Pi's Grafana provisioning directory
scp grafana-dashboards/*.json pi@<pi-ip>:/mnt/sensor-data/grafana/dashboards/
# Auto-imported within 10 seconds
```

**Manual (via API):**
```bash
curl -X POST -u "$GRAFANA_USER:$GRAFANA_PASSWORD" \
  -H 'Content-Type: application/json' \
  -d @grafana-dashboards/soil-moisture-main.json \
  http://<pi-ip>:3000/api/dashboards/db
```

### Remote Access

**Public Access (Cloudflare Tunnel)**
```bash
cd rpi-setup
./install-cloudflare-tunnel.sh
./configure-grafana-anonymous.sh
```
Dashboards publicly accessible at `https://soil.owenmedeiros.com` (anonymous read-only, no login required).

**Local Anonymous Access**
```bash
cd rpi-setup
./configure-grafana-anonymous.sh
```
Dashboards viewable at `http://<pi-ip>:3000` without login (Viewer role, read-only).

**Public Snapshot** (static snapshot)
1. Open dashboard → Share icon → Snapshot tab
2. Set expiry → Publish to snapshot.raintank.io
3. Copy public URL (no login required, static snapshot)

> For **Grafana Cloud** live public dashboards, see [docs/README.md](docs/README.md#grafana-cloud-alternative-public-access---deprecated).

---

## InfluxDB Data Schema

### Measurements

**1. `sensor_reading`** — Soil moisture and telemetry (every 5 minutes)

| Tag | Example | Description |
|-----|---------|-------------|
| `device_id` | `sensor-1` | Sensor identifier |
| `location` | `bed-room` | Physical location |

| Field | Type | Description |
|-------|------|-------------|
| `moisture` | float | Soil moisture % (0–100) |
| `raw_adc` | int | Raw ADC value (0–1023) |
| `rssi` | int | WiFi signal dBm |
| `uptime` | int | Seconds since boot |
| `free_heap` | int | Available RAM bytes |
| `crashes` | int | Crash counter |

**2. `sensor_heartbeat`** — Health telemetry (every 60 seconds)

| Tag | Example | Description |
|-----|---------|-------------|
| `device_id` | `sensor-1` | Sensor identifier |
| `location` | `bed-room` | Physical location |

| Field | Type | Description |
|-------|------|-------------|
| `uptime` | int | Seconds since boot |
| `free_heap` | int | Available RAM bytes |
| `rssi` | int | WiFi signal dBm |
| `heartbeat_count` | int | Heartbeats sent since boot |
| `fw_version` | string | Firmware version and build commit, e.g. `2.5.0+1a2b3c4` |

**3. `sensor_diagnostics`** — Event tracking (on-demand)

| Tag | Example | Description |
|-----|---------|-------------|
| `device_id` | `sensor-1` | Sensor identifier |
| `location` | `bed-room` | Physical location |
| `event_type` | `wifi_disconnect` | Event category |

| Field | Type | Description |
|-------|------|-------------|
| `event_reason` | string | Human-readable reason |
| `event_count` | int | Cumulative event count |
| `free_heap` | int | RAM at event time |
| `rssi` | int | WiFi signal at event time |
| `queue_size` | int | Queue depth at event time |

**4. `climate_reading`** — DHT22 temperature/humidity (every 5 minutes)

| Tag | Example | Description |
|-----|---------|-------------|
| `device_id` | `sensor-8` | Sensor identifier |
| `location` | `living-room` | Physical location |

| Field | Type | Description |
|-------|------|-------------|
| `temperature_c` | float | Temperature °C |
| `temperature_f` | float | Temperature °F |
| `humidity` | float | Relative humidity % |
| `uptime` | int | Seconds since boot |
| `rssi` | int | WiFi signal dBm |
| `free_heap` | int | Available RAM bytes |

**5. `rpi_system_metrics`** — Raspberry Pi health (every 60 seconds)

| Field | Type | Description |
|-------|------|-------------|
| `cpu_percent` | float | CPU usage % |
| `cpu_temp` | float | CPU temperature °C |
| `ram_percent` | float | RAM usage % |
| `ram_used_mb` | int | Used RAM MB |
| `ram_free_mb` | int | Free RAM MB |
| `disk_percent` | float | Disk usage % |
| `disk_used_gb` | float | Used disk GB |
| `disk_free_gb` | float | Free disk GB |
| `uptime_seconds` | int | System uptime |
| `load_1min` | float | 1-min load average |
| `load_5min` | float | 5-min load average |
| `load_15min` | float | 15-min load average |

**Example Flux query:**

```flux
from(bucket: "sensor-readings")
  |> range(start: -24h)
  |> filter(fn: (r) => r._measurement == "sensor_reading")
  |> filter(fn: (r) => r._field == "moisture")
  |> filter(fn: (r) => r.device_id == "sensor-1")
```

The same schema lives in [`influx-schema.json`](influx-schema.json) in a form CI
can read: `scripts/check-no-data-panels.py` fails the build when a dashboard
queries a measurement or field nothing writes. Add a field there in the same
commit that starts writing it.

---

## Continuous Integration

Every push and pull request runs [`.github/workflows/ci.yml`](.github/workflows/ci.yml).
Nothing in CI talks to the Pi — all of it works on the repository alone.

| Job | What it checks |
|-----|----------------|
| **Dashboards** | `sensors-config.json` validates; every tracked JSON parses; `soil-moisture-main.json` and `sensor-explorer.json` still match what `generate-dashboard.py` produces; no panel would render "No Data"; the panel checker's own self-test |
| **Shell & Python** | every `.sh` parses under `bash -n`, ShellCheck at warning severity, `ruff check` on every `.py`, `VERSION` agrees with the changelog, every relative link in the Markdown files resolves, the flash script's offline tests (`tests/test-flash-fleet.sh`), the alerting scripts over multi-run sequences against mock InfluxDB and Slack (`tests/test-alert-state.py`), the backup installer's tests, every `.py` compiles |
| **Backup & restore** | `sensor-backup.sh` and `restore-influxdb.sh` against a real InfluxDB of the version the Pi runs: a backup is taken, copied to a restic repository, restored as a rehearsal, used to put deleted readings back and to rebuild an empty database (`tests/test-backup-restore.sh`) |
| **Secret scan** | no InfluxDB token, Slack webhook, inline systemd secret, private key, firmware credential, literal `user:password` or admin password in tracked files |
| **Gitleaks** | the same question asked of every commit a pull request adds, so a secret that is committed and then removed is still caught |
| **Firmware** | the host unit tests pass (`pio test -e native`), and the ESP8266 firmware compiles against `secrets.h.example` as both a soil and a climate build |

Run the same checks before pushing:

```bash
./scripts/run-ci-checks.sh                  # everything except the firmware build (and the backup/restore test, unless influxd and influx are installed)
./scripts/run-ci-checks.sh --with-firmware  # add the firmware unit tests and both PlatformIO compiles
```

### The "No Data" check

A panel goes blank in Grafana long before anyone notices, and the usual cause is
a query that can never match anything — a field name that nothing writes, a
measurement that was renamed, a `_field` filter naming what is actually a tag.
`scripts/check-no-data-panels.py` reads every dashboard in `grafana-dashboards/`
and compares each query against `influx-schema.json` and `sensors-config.json`:

```bash
./scripts/check-no-data-panels.py            # human-readable report
./scripts/check-no-data-panels.py --format json
```

It flags a panel when the query uses the wrong datasource UID or bucket, has no
query at all, filters on an unknown measurement/field/tag, names a `device_id`
that is not configured, reads without a `range()`, has unbalanced brackets, or
uses a `${variable}` the dashboard never defines.

If a query is right and the checker is wrong — data written by something outside
this repo, say — add the field to `influx-schema.json`, or add an entry with a
reason to `tests/no-data-allowlist.json`.

---

## 🔐 Secrets Management

No secrets are committed to this repository. They live in gitignored/local files only:

| Secret | Location | Notes |
|--------|----------|-------|
| WiFi SSID/password | `firmware/src/secrets.h` (gitignored) | Copy from `secrets.h.example` |
| InfluxDB write token (firmware) | `firmware/src/secrets.h` (gitignored) | Compiled into firmware |
| InfluxDB token + Grafana creds (Pi) | `/mnt/sensor-data/config/panel-health.env` (chmod 600) | Loaded by systemd `EnvironmentFile=` |
| Slack webhook URL | `/mnt/sensor-data/config/slack_webhook_url` (chmod 600) | Read at runtime by `send-slack-alert.sh` |

`.gitignore` blocks `*.env`, `*.token`, `*secret*`, `*webhook*`, `*.backup`, and
`firmware/src/secrets.h`. To rotate the Slack webhook, revoke it in Slack and
overwrite the file — no redeploy needed. To rotate the InfluxDB token, generate a
new one in InfluxDB, update `secrets.h` + `panel-health.env` + the Grafana
datasource, reflash sensors, then revoke the old token.

---

## Pi Services

| Service | Description |
|---------|-------------|
| `influxdb` | Time-series database (auto-restart on failure) |
| `grafana-server` | Dashboard server (auto-restart on failure) |
| `cloudflared` | Cloudflare Tunnel for public HTTPS access |
| `sensor-health-check.timer` | Every 10 min: Slack alert when a sensor or the database stops (once per outage, daily reminder) |
| `soil-moisture-check.timer` | Every 30 min: Slack alert when a plant's 30 minute mean drops below its threshold |
| `sensor-backup.timer` | Nightly backup at 3:00 AM: InfluxDB, Grafana, config; copied off the Pi when restic is configured (`rpi-setup/RECOVERY.md`) |
| `system-metrics-collector` | Pi CPU/RAM/disk monitoring (60s interval) |

```bash
# Check service status
sudo systemctl status influxdb grafana-server cloudflared system-metrics-collector

# View logs
journalctl -u influxdb -f
journalctl -u cloudflared -f
journalctl -u system-metrics-collector -f

# Restart services
sudo systemctl restart influxdb grafana-server cloudflared
```

---

## Development & Releases

### Versions and Releases

There are two version numbers, each written in one place:

| Version | Where | What it covers |
|---|---|---|
| System | [`VERSION`](VERSION) | The Pi scripts, dashboards and docs. Matches the newest release in [docs/CHANGELOG.md](docs/CHANGELOG.md) |
| Firmware | `FIRMWARE_VERSION` in `firmware/src/config.h` | What the boards run. Each board reports it, with the build's commit, as `fw_version` in its heartbeat |

Nothing else states a version; `scripts/check-versions.sh` fails CI if a copy creeps back in.

New changelog entries go under `## [Unreleased]`. To cut a release:

```bash
./scripts/bump-version.sh minor --dry-run   # show what would change
./scripts/bump-version.sh minor             # system: VERSION, and [Unreleased] becomes the new release
./scripts/bump-version.sh minor firmware    # the same, and FIRMWARE_VERSION too
```

**After running the script:**
1. Review changes: `git diff`
3. Commit and create PR: See [docs/BRANCH_PROTECTION.md](docs/guides/BRANCH_PROTECTION.md)

### Branch Protection

The `main` branch should be protected to prevent direct pushes and enforce PR workflow.

**Setup instructions:** See [docs/BRANCH_PROTECTION.md](docs/guides/BRANCH_PROTECTION.md)

**Quick setup via GitHub CLI:**

```bash
gh api repos/omedeiro/soil-sensor/branches/main/protection \
  --method PUT \
  --field required_pull_request_reviews[required_approving_review_count]=0 \
  --field enforce_admins=true \
  --field allow_force_pushes=false
```

---

## Documentation

| Document | Purpose |
|----------|---------|
| **[QUICK_REFERENCE.md](docs/reference/QUICK_REFERENCE.md)** | Quick reference for common sensor management tasks |
| **[grafana-dashboards/README.md](grafana-dashboards/README.md)** | Dashboard setup and customization |
| **[rpi-setup/README.md](rpi-setup/README.md)** | Raspberry Pi installation guide |
| **[docs/README.md](docs/README.md)** | Technical documentation |
| **[CHANGELOG.md](docs/CHANGELOG.md)** | Version history and release notes |

---

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| Upload times out | Serial monitor holding port | Close monitor, retry |
| WiFi `Status: 7` | Router auth reject / temp ban | Power cycle router |
| WiFi `Status: 0` | Board never saw router | Check 2.4 GHz band, move closer |
| `⚠️ CRASH DETECTED!` | Power supply issue | Try different USB cable/adapter |
| `[DB] ✗ POST failed (HTTP 401)` | Invalid InfluxDB token | Check `INFLUX_TOKEN` in `firmware/src/secrets.h` |
| `[DB] ✗ POST failed (connection refused)` | InfluxDB not running | `sudo systemctl status influxdb` |
| InfluxDB won't start | USB drive not mounted | `mount \| grep sensor-data` |
| Dashboard shows no data | Wrong time range | Set range to `Last 1 hour` |
| Grafana shows "NO DATA" | Normal for empty panels | E.g., no critical events = healthy |
| Chrome won't load InfluxDB | HSTS cache issue | Use Safari or clear HSTS cache |
| Public URL unreachable | Cloudflare Tunnel down | `sudo systemctl status cloudflared` |
| DNS not resolving | Propagation delay | Wait 1-5 minutes after tunnel setup |

---

## License

See [LICENSE](LICENSE) for details.