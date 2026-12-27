# Agent Instructions — Soil Sensor Project

## Communication Guidelines

**CRITICAL:** The phrase "You're absolutely right!" should NEVER be used in responses. Provide direct, objective technical information without validating language.

## Specialized Skills

Detailed, task-specific workflows have been moved into opencode skills under
`.opencode/skills/`. They load automatically when a task matches. Load the
matching skill before doing the work rather than guessing.

| Skill | Use it for |
| ----- | ---------- |
| **`soil-sensor-firmware`** | Building/flashing ESP8266 (`pio run`, upload, `pio device monitor`), editing `config.h`, device type (soil/climate/DHT22), calibration, WiFi provisioning, serial monitor messages, multi-sensor setup, hardware constraints |
| **`grafana-dashboard-config`** | Editing `sensors-config.json`, validate→generate→upload dashboards, adding a sensor, changing plant names/colors/thresholds, watering-history dashboard |
| **`grafana-troubleshooting`** | Grafana unreachable, Cloudflare Tunnel, "No Data"/datasource UID fixes, panel-health monitor, Slack alerts, secret storage |
| **`sensor-offline-troubleshooting`** | ESP8266 stopped posting, power-cycle recovery, sensor health monitoring, InfluxDB last-reading queries |
| **`rpi-server-ops`** | Raspberry Pi install, InfluxDB/Grafana setup, tokens/buckets, `test_influx_write.sh`, end-to-end testing, legacy Flask/SQLite server |

## Standard PR Workflow

`main` is protected — never push to it directly. Full details in
`docs/guides/BRANCH_PROTECTION.md`. Summary:

1. `git checkout -b feature/<name>` (or `fix/`, `docs/`, `hotfix/`)
2. Make changes; for dashboards: edit `sensors-config.json` → `./scripts/validate-config.py` → `./scripts/generate-dashboard.py` → deploy
3. New changelog entries go under `## [Unreleased]` in `docs/CHANGELOG.md`. To cut a release: `./scripts/bump-version.sh <major|minor|patch> [firmware]` (the system version lives only in `VERSION`, the firmware version only in `firmware/src/config.h`)
4. `./scripts/run-ci-checks.sh` — runs exactly what CI runs, minus the firmware build
5. `git push -u origin <branch>` then `gh pr create` with summary/changes/testing checklist
6. Merge with `gh pr merge --squash` after review

## CI (`.github/workflows/ci.yml`)

Six jobs run on every push and PR; none of them need the Pi.

| Job | Checks |
| --- | ------ |
| **Dashboards** | `validate-config.py`; all tracked JSON parses; `soil-moisture-main.json` and `sensor-explorer.json` still match `generate-dashboard.py` output; `check-no-data-panels.py`; `tests/test-no-data-checker.sh` |
| **Shell & Python** | `bash -n` on every `.sh`, `shellcheck --severity=warning` (settings in `.shellcheckrc`), `ruff check` (rules in `ruff.toml`), `tests/test-flash-fleet.sh` (the real `flash-fleet.sh` against stubbed `pio`/`ping`/`arp`/`ssh`), `tests/test-alert-state.py` (the real alerting scripts against a mock InfluxDB and Slack, over several runs), `tests/test-remove-legacy-monitors.sh`, `tests/test-site.py` (the standalone site in `site/` against a fake InfluxDB), `tests/test-install-backup.sh`, `scripts/check-versions.sh` and `tests/test-bump-version.sh`, `scripts/check-doc-links.py` (every relative Markdown link and `#heading` resolves; offline) and its self-test, `py_compile` on every `.py` |
| **Backup & restore** | `tests/test-backup-restore.sh`: the real `sensor-backup.sh` and `restore-influxdb.sh` against a scratch InfluxDB whose binaries are lifted from the image `rpi-setup/docker-compose.yml` pins, plus restic |
| **Secret scan** | `scripts/check-secrets.sh` — tokens, webhooks, inline systemd secrets, private keys, firmware credentials, literal `user:password` on curl, Grafana/InfluxDB admin passwords; `tests/test-check-secrets.sh` proves each rule |
| **Gitleaks** | pinned gitleaks with `.gitleaks.toml` over the working tree and over the commits the PR or push adds (not the old history) |
| **Firmware** | `pio test -e native` (host unit tests for `firmware/lib/sensor_core`), then `pio run -e esp8266` against `secrets.h.example` for both device types (soil, and climate via `-DDEVICE_TYPE=1`) |

`scripts/check-no-data-panels.py` is the static counterpart to the Pi's live
panel-health monitor: it compares every dashboard query against
`influx-schema.json` (measurements/tags/fields as actually written by the
firmware and the Pi collectors) and `sensors-config.json`. A query filtering on
a field nothing writes — or on a *tag* via `_field ==` — fails the build.
Run everything locally with `./scripts/run-ci-checks.sh`. A check whose tool is not installed is reported as skipped, not passed.

Actions are pinned by commit and the pip tools CI installs (PlatformIO, ruff, shellcheck) by version in `.github/requirements-ci.txt`; Dependabot (`.github/dependabot.yml`) proposes the updates. Every job has a `timeout-minutes`.

## Architecture

**NEW SYSTEM (InfluxDB + Grafana on Raspberry Pi 5):**
- **ESP8266 firmware** (PlatformIO/Arduino) — reads sensor, POSTs to InfluxDB every 5 min
- **InfluxDB** (Raspberry Pi 5) — time-series database for sensor readings
- **Grafana** (Raspberry Pi 5) — dashboards, alerts, visualization
- **Raspberry Pi 5** — dedicated server, 256GB USB storage, automated backups

**OLD SYSTEM (deprecated, being replaced):**
- **Database server** (Python/Flask/SQLite on macOS) — to be phased out

**Working directories:**
- Firmware: `/firmware`
- Raspberry Pi setup: `/rpi-setup`
- Database (legacy): `/database`
- Documentation: `/docs`
- Tests: `/tests`
- Dashboard scripts: `/scripts`
- Standalone monitoring site (alternative to Grafana, see `site/README.md`): `/site`
- Grafana dashboards: `/grafana-dashboards`

## Common Mistakes to Avoid

1. **Wrong InfluxDB port:** InfluxDB is on 8086, not 5001 (5001 was legacy SQLite server)
2. **Wrong HTTP status code:** InfluxDB returns 204 (not 201) on successful write
3. **IP mismatch:** `DB_SERVER_URL` in `config.h` must match Raspberry Pi IP (10.128.198.28)
4. **Missing/invalid token:** `INFLUX_TOKEN` must be set in `firmware/src/secrets.h` (untracked; copy `secrets.h.example`) after InfluxDB setup
5. **Token permissions:** ESP8266 token needs **write** permission, Grafana token needs **read** permission
6. **Sensor voltage:** Must power sensor from 3.3V pin, not 5V (ADC max is 1.0V)
7. **Flashing without serial check:** Always run `pio device monitor` after upload to verify WiFi/DB connection
8. **Duplicate device IDs:** Each sensor must have unique `DEVICE_ID` in multi-sensor setup
9. **WiFi diagnostics disabled:** Set `ENABLE_WIFI_DIAGNOSTICS = true` in config.h for detailed logging
10. **Queue disabled:** Set `QUEUE_FAILED_READINGS = true` in config.h to survive network outages
11. **Editing auto-generated dashboards:** Never hand-edit `grafana-dashboards/soil-moisture-main.json` or `grafana-dashboards/sensor-explorer.json` — regenerate both from `sensors-config.json`
12. **Committing secrets:** Slack webhook / InfluxDB tokens and the Grafana admin password live only on the Pi under `/mnt/sensor-data/config/` (chmod 600), never in git. This repo is public. Systemd units must read them via `EnvironmentFile=`, never `Environment="INFLUX_TOKEN=..."`. Scripts take the Grafana login from `scripts/lib/grafana-auth.sh` (environment, then `panel-health.env`) and have no default password; docs write `-u "$GRAFANA_USER:$GRAFANA_PASSWORD"`, never a literal. CI runs `scripts/check-secrets.sh` and gitleaks (`.gitleaks.toml`)
13. **Alert state in /tmp:** rate-limit and alert-state files belong on `/mnt/sensor-data` — a reboot must not reset a 24h suppression window. Alert state is per sensor and per plant (`down-<id>.state`, `dry-<id>.state`), cleared on recovery; never key it on a set of sensors or stamp plants an alert did not name. After touching `check-sensor-health.sh`, `check-soil-moisture.sh` or `send-slack-alert.sh`, run `./tests/test-alert-state.py`
14. **Querying a field nothing writes:** a dashboard query filtering on an unknown `_field` (or on a *tag* such as `event_type` via `_field ==`) renders "No Data" forever. `influx-schema.json` is the contract; `./scripts/check-no-data-panels.py` enforces it in CI. When firmware starts writing a new field, add it to `influx-schema.json` in the same commit
15. **Hard-coded `aggregateWindow` on a time-picker panel:** a query over `v.timeRangeStart`/`v.timeRangeStop` with a fixed `every: 5m` returns more points than Grafana will draw once the range is long enough, and the panel is truncated with "A query returned too many datapoints". Use `every: v.windowPeriod` and set the panel's min interval (`"interval": "5m"`) to the sensor's sample rate. Fixed windows are fine only on queries with a fixed `range(start: -6h)`
16. **Restoring InfluxDB by hand:** never move, copy or unpack files into `/mnt/sensor-data/influxdb`. An `influx backup` is not a copy of the data directory. Use `rpi-setup/scripts/restore-influxdb.sh` (`--verify` to rehearse, `--bucket` to put readings back, `--full` for a new drive). After touching it or `sensor-backup.sh`, run `./tests/test-backup-restore.sh` (needs `influxd` and `influx` on `PATH`; CI runs it against the pinned image), and re-run `sudo ./rpi-setup/install-backup.sh` on the Pi, because the timer runs the copy in `/usr/local/bin`

## System Information

**Raspberry Pi 5 Server:**
- Username: `omedeiro`
- IP Address: `10.128.198.28` (DHCP on the current home network since 2026-11-28; previously `192.168.99.134` on the old one). SSH alias: `pi-ip`
- InfluxDB: `http://10.128.198.28:8086`
- Grafana (local): `http://10.128.198.28:3000`
- Monitoring site (public): `https://soil.owenmedeiros.com`, served by `site/server.py` on the Pi at `:8088` from its own checkout `~/soil-site` (user unit `soil-site.service`). Grafana is local-network only since 2026-12-25
- Data Storage: `/mnt/sensor-data` (256GB USB drive)
- Cloudflare Tunnel: `soil-sensor-grafana` (ID: 4b8088b1-4a61-4e5e-98c9-c446b1840964). **Cloudflare-managed since 2026-12-25**: its route (`soil.owenmedeiros.com` → `http://localhost:8088`) lives in Cloudflare, and the `ingress:` block in `/etc/cloudflared/config.yml` on the Pi is ignored. Change the route in the Cloudflare dashboard or API, not in that file; see `site/README.md`

**ESP8266 Sensors (all on firmware v2.4.0, DHCP, OTA-updatable):**
- **sensor-1** (living-room, Peperomia Ginny; was the bed-room Rubber Tree until Dec 2026): `10.128.198.37` (MAC: 68:c6:3a:f6:b3:ae) - online
- **sensor-2** (living-room, Monstera): `192.168.99.149` (MAC: 48:3f:da:19:c0:86) - online
- **sensor-3** (living-room, Avocado): `192.168.99.70` (MAC: 40:91:51:4f:d9:97) - online
- **sensor-4** (guest-room, Micro Greens): `192.168.99.105` (MAC: 48:3f:da:aa:fe:d7) - online
- **sensor-5** (bed-room, ZZ Plant): `192.168.99.89` (MAC: 34:ab:95:16:51:d9) (ESP-1651D9, Wi-Fi 2.4GHz n) - online (weakest signal, RSSI ≈ -71 dBm)
- **sensor-6** (living-room, Ficus Elastica Ruby): `192.168.99.38` (MAC: 48:3f:da:62:f9:07) (Wi-Fi 2.4GHz n) - online
- **sensor-7** (guest-room, Parsley): `192.168.99.141` (MAC: 84:cc:a8:a7:96:32) (Wi-Fi 2.4GHz n) - online
- **sensor-8** (living-room, Ambient Climate — **DHT22/AM2302**, not soil): `192.168.99.182` (MAC: 48:55:19:e6:6c:af) - online
- **sensor-9** (guest-room, Ambient Climate — **DHT22/AM2302**, not soil): `192.168.99.48` (MAC: 7c:87:ce:80:4d:36) - online (not in sensors-config.json; climate sensors are excluded from the soil dashboard config)
- All sensors use **DHCP** (static IP disabled in v2.4.0 — it caused a "thinks it's connected forever" failure after power cycles). IPs above are current DHCP leases; use MAC/ARP to relocate a sensor if its IP changes. Sensors can be unplugged and moved to any outlet; they rejoin automatically.
- **Flashing:** always `cd firmware && ./flash-fleet.sh` (`--only sensor-N` for one board, `--dry-run` to locate and identify every board without building, `--usb <port>` with `--only` for a board OTA cannot reach). It builds each board with its own identity, refuses to flash an address whose MAC is not the one in `sensors-config.json`, and only reports success once the board's heartbeat carries the new `fw_version`. Never run a bare `pio run -e esp8266-ota --target upload`: without the `-D` identity flags it stamps the fallback identity (`sensor-9` / `guest-room`) onto whichever board it reaches. OTA password: `OTA_PASSWORD` in `firmware/src/secrets.h`.
- Web Dashboard: `http://<sensor-ip>` (e.g., `http://192.168.99.110`)
- Reading Interval: 5 minutes (300000ms)

## Status Files Reference

**Documentation:**
- `docs/README.md` — Technical documentation (WiFi stability, Grafana Cloud setup, InfluxDB notes)
- `docs/guides/TROUBLESHOOTING_NO_DATA.md` — Panel health troubleshooting guide (v2.9.0)
- `influx-schema.json` — InfluxDB measurements/tags/fields as written by the firmware and Pi collectors (checked in CI)
- `.github/workflows/ci.yml` — CI: dashboards, shell/python, backup and restore, secret scan, gitleaks, firmware build
- `docs/guides/SLACK_NOTIFICATIONS.md` — Slack alerting: low moisture, sensor down, system down
- `grafana-dashboards/README.md` — Dashboard installation, customization, and alert setup
- `README.md` — Project overview and setup instructions
- `AGENTS.md` — This file (agent instructions index + core reference)
- `.opencode/skills/` — Task-specific skill workflows (see Specialized Skills above)
