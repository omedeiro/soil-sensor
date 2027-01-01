# Changelog

All notable changes to the Soil Moisture Monitoring System are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Added

#### Hardware: D1 mini Build
- **`hardware/D1_MINI.md` and `hardware/d1-mini-wiring.svg`** — wiring for the USB-C D1 mini (CH340C, ESP-12F): the sensor cable soldered to 3V3, GND and A0 from the ESP-12F side, its JST end kept. The housing for it is `parts/soil_sensor_mini_pod.py` in mech-design

### Changed

#### Sensor Rename
- **sensor-7 is now "Avocado - Blue Pot"** (was "Parsley") — `sensors-config.json`, the dashboards and the docs. Readings are stored by `device_id`, so the history from before the change is the parsley's

#### Monitoring Site: A Favicon That Shows Everywhere
- **New sprout icon** for the site's browser tab, replacing the green drop
- **`favicon.ico` and `apple-touch-icon.png` added** next to `favicon.svg` — Safari does not use SVG favicons and asks for `/favicon.ico`, which was a 404, and a phone home-screen shortcut had no icon

#### The Public Address Serves the Standalone Site
- **`soil.owenmedeiros.com` now serves `site/`** (2026-12-25) instead of Grafana. Grafana is reachable on the local network only, at port 3000
- **The Cloudflare Tunnel is Cloudflare-managed** — its route lives in Cloudflare, not in `/etc/cloudflared/config.yml` on the Pi, whose `ingress:` block is now ignored. One-way migration; `site/README.md` says how to change the route
- **Docs corrected** — README dashboard access and architecture, AGENTS.md system information (the tunnel ID listed there was a deleted tunnel's)

#### Docs: Links That Resolve, and Which Instructions Are Current
- **`scripts/check-doc-links.py`** — New, in CI: every relative link in the tracked Markdown files must point at a file that exists, and a `#heading` at a heading that exists. Offline; external URLs are not fetched. `tests/test-check-doc-links.sh` (12 checks)
- **16 broken links fixed** — left behind when the docs moved under `docs/guides` and `docs/reference`; two pointed at a `firmware/README.md` that never existed
- **The InfluxDB token goes in `secrets.h`** — nine places (README, AGENTS.md, DIAGNOSTICS_REFERENCE, docs/README, two skills) still said to put it in the tracked `config.h`
- **Notes on which instructions are current** — `rpi-setup/README.md` says that the native `install.sh` path and the Docker path are both documented and only one is in service; `docs/reference/RELIABILITY.md` is marked as written for the native install; `docs/archive/README.md` (new) says the archived incident reports are a record, not instructions
- **Dashboard counts agree** (8)

#### Tooling: One Version Source, Stricter Linting, Pinned CI
- **`VERSION` is the system version and `firmware/src/config.h` the firmware version; nothing else states one** — the README title said v2.12.1, a README heading v2.3.0 and the dashboards README v2.11.2 while the changelog was at 2.14.0 and the firmware at 2.5.0. Those copies are removed, and `scripts/check-versions.sh` fails CI if `VERSION` and the changelog disagree or a copy comes back
- **`scripts/bump-version.sh` works again** — its `sed` patterns spanned lines and matched headings that no longer exist, so it changed nothing. It now bumps `VERSION` (and `FIRMWARE_VERSION` with `firmware`), turns `[Unreleased]` into the new release, checks everything before writing anything, has `--dry-run`, and no longer prompts. `tests/test-bump-version.sh` (26 checks)
- **ShellCheck runs at warning severity** (was error only) with a `.shellcheckrc`; the 25 warnings are fixed (unused variables removed, `cd` without a failure path, an unquoted `trap`, a word-split array read)
- **`ruff check` in CI** with `ruff.toml` (pyflakes, import order, likely bugs, old syntax, `subprocess.run` without `check=`); the 50 findings are fixed, among them two bare `except:` in the Pi metrics collector
- **`run-ci-checks.sh` reports a missing tool as skipped** — ShellCheck and gitleaks used to count as passed when they were not installed
- **CI is pinned** — actions by commit, PlatformIO, ruff and ShellCheck by version (`.github/requirements-ci.txt`), the ESP8266 platform at `espressif8266@4.2.1`; every job has a timeout; `.github/dependabot.yml` proposes updates for actions, the pip tools and the image digests in `docker-compose.yml`

#### Backups: One Tested Backup, One Tested Restore, and a Copy Off the Pi
- **`rpi-setup/scripts/restore-influxdb.sh` replaces `recover-influxdb.sh`** — the old script moved the live data directory aside and then tried to restore by unpacking files that an `influx backup` does not contain, so it failed with the database already moved away. The new one only uses `influx restore` against the running database and never touches the data directory. `--list` shows the backups; `--verify` restores one into a scratch bucket, counts the readings and deletes the scratch bucket; `--bucket` puts readings back into `sensor-readings` without changing the bucket's ID, so the sensors' and Grafana's tokens keep working and newer readings are kept; `--full` rebuilds an empty InfluxDB including users and tokens, so no sensor needs reflashing after a drive replacement
- **`sensor-backup.sh` now backs up everything a rebuild needs** — besides `influx backup` it writes `system_<timestamp>.tar.gz` with Grafana's database (dashboards, datasources, users), `/mnt/sensor-data/config` (tokens, Slack webhook), the Cloudflare tunnel credentials, `/etc/default/grafana-server` and `docker-compose.yml`. The backup directory is `chmod 700`, the archive `600`
- **Off-device copy with restic** — set `RESTIC_REPOSITORY` and `RESTIC_PASSWORD_FILE` in `/mnt/sensor-data/config/backup.env` and each night's backup is copied to another machine or a bucket (14 daily, 8 weekly, 12 monthly snapshots). Until it is set, a weekly Slack message says the backups are on the drive they protect. Every restic call has a time limit, so an unreachable repository ends in an alert, not in a unit that hangs until systemd kills it
- **A backup is restored to prove it** — every Sunday (`BACKUP_VERIFY=always` for every night) the new backup goes through `restore-influxdb.sh --verify`; a backup that does not restore is a failed backup and alerts
- **Dead-man heartbeat for the backup** — `BACKUP_HEARTBEAT_URL` is pinged only after a night in which every step succeeded, so an outside service notices the nights where nothing ran at all
- **The failure alert works again** — it called `/usr/local/bin/send-slack-alert.sh`, which nothing installs; the script is now found in the checkout
- **`rpi-setup/install-backup.sh`** — New: installs or refreshes both scripts, the unit and the 03:00 timer, creates a commented `backup.env`, and with `--check` reports what is missing (no sudo). `install.sh` calls it
- **`sensor-backup.service` gets `TimeoutStartSec=3600`** and runs at low CPU and IO priority
- **The InfluxDB watchdog no longer restores on its own** (`install-reliability.sh`) — on a missing bolt file it unpacked the newest backup's files into the data directory, the same untested path as the old recovery script, and a missing bolt file usually means the drive is not mounted. It now restarts InfluxDB or says what to check
- **`check-soil-moisture.sh` accepts a threshold with a decimal point** — `--threshold 44.5`, or a decimal `thresholds.alert` in `sensors-config.json`, made the re-arm arithmetic fail for every plant; each was skipped and the check exited 0 having checked nothing
- **`tests/test-backup-restore.sh`** — New: 56 checks against a real InfluxDB started for the test (in CI, the binaries are lifted from the image `docker-compose.yml` pins): a normal night, loud failures, the restic copy, the rehearsal restore, putting deleted readings back, rebuilding an empty database. New CI job **Backup & restore**. `tests/test-install-backup.sh` (24 checks) covers the installer
- **`rpi-setup/RECOVERY.md`** — "Backup and Restore Procedures" rewritten around the two scripts; the hand-written `docker exec ... influx backup` variants are gone

#### Pi Alerting: Per-Sensor State, and the Reboot-Loop Monitor Is Gone
- **A sensor that fails twice in a day alerts twice** — `check-sensor-health.sh` keyed its 24 hour suppression on the *set* of offline sensors and never cleared it, so down, recovered, down again was silent until the next day, and a sensor rejoining an earlier offline set was masked the same way. State is now per sensor (`down-<id>.state`), cleared on recovery. A newly failed sensor alerts straight away even when others are already down, and the message lists everything that is down with the new one marked
- **One late reading is not an outage** — a sensor, or the whole system, must fail on two checks in a row before it alerts (`--confirm-checks`, default 2). With checks every 10 minutes an outage is reported 25 to 35 minutes after the last reading. A single InfluxDB restart no longer pages
- **Recovery messages say what is still down**, and a system-wide outage is followed by "System Recovered"
- **An alert Slack did not accept is sent on the next run** for system-down as well; nothing is stamped until Slack answers 200
- **`check-soil-moisture.sh` judges the mean of the last 30 minutes**, not the latest reading, so one noisy sample neither alerts nor re-arms
- **Each plant keeps its own reminder clock** — a delivered alert used to re-stamp every dry plant, so a plant that had been dry for 20 hours had its 24 hour reminder restarted whenever any other plant alerted. Only the plants named in the message are stamped
- **`send-slack-alert.sh` gives up** — each attempt is limited to 10 s to connect and 20 s in total. A webhook that accepted the connection and never answered used to hold the check, and its timer, for ever. The response is read from a private temp file instead of a fixed path in `/tmp`
- **`sensor-health-check.service` and `soil-moisture-check.service` get `TimeoutStartSec=300`**, and their timers lose `Requires=` on the service, which ran the check an extra time whenever the timer unit itself was started
- **Removed `sensor-health-monitor.sh` and its service** — a root loop that rebooted the Pi after three failed checks, counted a full disk or a hot CPU as a failure, and kept its 24 hour reboot cooldown in `/var/run`, which a reboot erases. `install.sh` no longer installs it
- **Removed `install-filesystem-protection.sh`** — it read the drive's UUID from a hard-coded `/dev/sda1`; with an empty result its `sed` matched every `UUID=` line and rewrote the root and boot entries in `/etc/fstab`
- **Removed `daily-health-report.sh` (four hard-coded sensors out of nine) and `install-sensor-monitoring.sh`** (wrote the token into a unit file, required the native `influxdb` service). `install-health-timers.sh` is the installer for sensor monitoring
- **`rpi-setup/remove-legacy-monitors.sh`** — New: run on the Pi, it reports which retired monitors are still installed and, with `--apply`, disables and removes them. Deleting a script from the repo does not stop a copy that is already running
- **`tests/test-alert-state.py`** — New: 46 checks that run the real alerting scripts through multi-run sequences against a mock InfluxDB and Slack (outage, recovery, same outage again, another sensor failing later, Slack down, reminders, a webhook that never answers). **`tests/test-remove-legacy-monitors.sh`** — New: 20 checks. Both run in CI

#### Fleet Flashing: Identify the Board First, Confirm the Build After
- **`firmware/flash-fleet.sh` checks the board's MAC before flashing** — the fleet is on DHCP, and the script took its targets from the `ip` fields in `sensors-config.json` and only pinged them. A reshuffled lease would have put one sensor's identity on another board and merged two plants' histories. It now finds each board by its mDNS name (`<device-id>.local`) and falls back to the configured IP, then compares the address's MAC (from the ARP table) with the `mac` in the config and refuses to build or upload on a mismatch or when the MAC cannot be read (`--no-mac-check` overrides)
- **Success now means the board reports the new build** — the old canary check passed if the device had written anything in the last 15 minutes, which the previous firmware's last heartbeat always satisfied, so a canary that never booted still passed; the other eight boards were not checked at all. Every board must now send a heartbeat, newer than the flash, whose `fw_version` (new in firmware 2.5.0) equals the version string found in the binary that was uploaded
- **The run stops at the first failure** instead of carrying on through the fleet (`--keep-going` restores the old behaviour after the canary)
- **`--dry-run` locates and identifies every board** without building or needing the Pi, so the device table can be checked before a real run
- **`--only <id> --usb <port>`** flashes over a cable with the same per-device identity and the same confirmation
- **Removed `flash-ota-canary.sh`, `flash-all-ota.sh`, `flash-sensor.sh`, `flash-usb-interactive.sh`, `flash-all-sensors.sh` and `firmware/lib/config-helpers.sh`** — each was broken or unsafe (one build for every board, the fallback identity flashed onto any board, `sed` edits of tracked files, bash 4 only), and the README still recommended them. `flash-fleet.sh` is the one way to flash
- **`tests/test-flash-fleet.sh`** — New: 40 offline checks that run the real script against stubbed `pio`, `ping`, `arp` and `ssh` (wrong board at the address, unreadable MAC, canary that never reports, old build still running, stop at first failure). Runs in CI and in `scripts/run-ci-checks.sh`
- **Docs** — `AGENTS.md` and the firmware skills no longer suggest a bare `pio run -e esp8266-ota --target upload`, which carries the fallback identity (`sensor-9` / `guest-room`)

#### Firmware 2.5.0: Offline Queue, Version Reporting, First Unit Tests
- **Offline queue holds 12 hours, not 100 minutes** — `MAX_QUEUE_SIZE` 20 → 144 readings at 36 bytes each (static RAM use rises by about 4 KB, 34.5 KB → 38.5 KB of 80 KB). When full, the oldest reading is replaced instead of the newest being refused. Still RAM-only: a reboot clears it
- **Queued readings go out in one request** — up to `MAX_DRAIN_PER_LOOP` (12) lines per POST instead of one POST each, so a 12-hour backlog clears in about an hour. If InfluxDB rejects a batch, it is retried line by line so only the bad line is discarded. `MAX_DRAIN_TIME_MS` is gone
- **`sensor_heartbeat` gains `fw_version`** (string, e.g. `2.5.0+1a2b3c4`) — the version plus the git commit of the build, stamped by the new `firmware/scripts/git_version.py`. Added to `influx-schema.json`. This is what makes "which build is each board running" answerable from InfluxDB. The boot banner prints the same string instead of a hardcoded `v2.1`
- **The first reading is taken from `loop()`**, not `setup()`, so OTA is already being serviced when the first read and POST run
- **`firmware/lib/sensor_core/`** — New: the logic that needs no hardware (line protocol, clock validation, calibration maths, write-result classification, the queue and its drain) moved out of `src/` so it can be compiled on a laptop. `reading_queue.{h,cpp}` is replaced by `core::ReadingRing`; tag values are now escaped
- **`firmware/test/test_sensor_core/`** — New: 33 host unit tests (`pio test -e native`), including the drain against a fake InfluxDB that is down, rejects one line of a batch, or dies half-way
- **`firmware/platformio.ini`** — New `[env:native]` for the tests; `default_envs = esp8266` so a bare `pio run` no longer also processes the OTA upload environment
- **CI** — the firmware job runs the unit tests and now compiles the climate variant (`-DDEVICE_TYPE=1`, sensors 8 and 9) as well as the soil one; `scripts/run-ci-checks.sh --with-firmware` does the same

#### WiFi Setup Portal Redesign
- **`firmware/src/wifi_portal.{h,cpp}`, `firmware/src/portal_page.h`** — New: the `SoilSensor-Setup` portal is now our own single-page UI instead of the stock WiFiManager pages. Networks are scanned before the phone connects and listed strongest-first with signal bars; tapping one opens the password field in place, and joining reports live progress, a specific failure reason (wrong password / out of range), and the sensor's new IP on success. Light and dark themes, one HTTP request to load, no external assets
- **`firmware/src/wifi_manager.{h,cpp}`** — Uses credentials saved by the portal on later boots, opens the portal when there are none or they fail; continues booting after a successful join instead of restarting. Behaviour with hardcoded `WIFI_SSID` is unchanged (the portal is never opened)
- **`firmware/platformio.ini`** — Dropped the `tzapu/WiFiManager` dependency

#### Main Dashboard Redesign: Plant Cards
- **`grafana-dashboards/soil-moisture-main.json`** — New layout, same uid (`soil-moisture-main-v2`), title, `now-7d` range and 5m refresh; every panel that was there is still there with its id and query. New at the top: a **💧 Needs Water** tile (count of plants below their `thresholds.low`, "All good" when zero) and one **status card per plant** (ids 201+) with current moisture, a sparkline, red / yellow / green from that plant's `thresholds.low` / `thresholds.medium`, and the time since its last reading. Below that: the status strip (System Status, Raspberry Pi Uptime, Last Updated), a "Moisture by plant" row (bar gauge, then the per-plant traces two to a row with the dry zone shaded red), and an "Ambient climate" row (stats now labelled per room, trends side by side). 60 grid rows tall on desktop instead of 94; panels are emitted in phone reading order. On a phone the page is longer than before (the eight new tiles stack one per row), with the watering answer and every plant's status first. The cards and Needs Water use a fixed 7-day lookback rather than the time picker, so they always show the current state and always agree with each other: a dry plant whose sensor has gone silent stays counted on its last value. Dashboard `version` 6 → 7
- **`scripts/generate-dashboard.py`** — `tile_grid` / `two_column_grid` compute the grid from the number of sensors, so adding a sensor is still a config-only change. New builders `create_needs_water_panel`, `create_plant_card_panel`, `create_row_panel`; the existing builders accept an optional `grid_pos`. `sensors[].thresholds.low/medium` are now used by the generator (cards, Needs Water, dry-zone band). `sensor-explorer.json` is unchanged
- No new InfluxDB fields, no plugins, no config or schema changes

#### Main Dashboard Split: Traces vs. Dropdown
- **`grafana-dashboards/soil-moisture-main.json`** — The Sensor dropdown and the four panels that filtered on it (the colored plant heading, "Current Moisture Levels", "Moisture Trends", "Raw ADC Values") are gone. What is left needs nothing selected first: the status bar, one full-width single-trace moisture panel per plant, and the ambient temperature/humidity panels. `templating.list` is now empty, and the per-plant traces moved up under the status bar with ambient climate below them
- **`grafana-dashboards/sensor-explorer.json`** — New generated dashboard (uid `sensor-explorer-v1`, tags `overview`, `sensors`, `explorer`) holding exactly what moved off the main dashboard: the custom Sensor variable and the four panels that read `${sensor}`
- **`scripts/generate-dashboard.py`** — Now generates both dashboards. Panel builders take their grid `y` position from the caller instead of hardcoding it, so each dashboard lays out its own panels
- **`scripts/upload-dashboard-to-pi.sh`** — Uploads both generated dashboards; pass a file name to deploy just one
- **`grafana-dashboards/import-all-dashboards.sh`** — Imports `sensor-explorer.json` too
- **CI** — the generated-dashboard drift check (`.github/workflows/ci.yml`, `scripts/run-ci-checks.sh`) now covers `sensor-explorer.json` alongside `soil-moisture-main.json`

### Added

#### Monitoring Site: Light/Dark Toggle
- **Sun/moon button in the top bar** switches the site between light and dark. Until it is used, the page follows the device as before
- **The choice is remembered per browser**, applied before the first paint (`site/static/theme.js`, loaded in `<head>`) so a dark page never flashes light on load
- **Choosing the device's own theme clears the saved choice**, so the page goes back to following the device

#### Continuous Integration
- **`.github/workflows/ci.yml`** — New: four jobs on every push and pull request, none of which need the Pi. *Dashboards* (config validation, JSON parse, generated-dashboard drift, "No Data" check, checker self-test), *Shell & Python* (`bash -n`, `shellcheck --severity=error`, `py_compile`), *Secret scan*, and *Firmware build* (`pio run -e esp8266` against `secrets.h.example`)
- **`scripts/check-no-data-panels.py`** — New: static "No Data" panel checker, the CI counterpart to the Pi's live `check-grafana-panels.py`. Compares every query in `grafana-dashboards/` against `influx-schema.json` and `sensors-config.json` and fails on a wrong datasource UID or bucket, a panel with no query, an unknown measurement/field/tag, a `_field` filter naming what is really a tag, an unconfigured `device_id`, a `from()` without `range()`, unbalanced brackets, or an undefined `${variable}`. Text and JSON output; exit 1 when a panel would render "No Data"
- **`influx-schema.json`** — New: the InfluxDB contract (measurements, tags, fields) derived from the code that writes each point, with the producer recorded per measurement. This is what the panel checker validates against
- **`tests/test-no-data-checker.sh`** + **`tests/fixtures/no-data/`** — New: self-test for the checker. One fixture must come back clean, one trips all ten rules, and the allowlist is exercised
- **`tests/no-data-allowlist.json`** — New: documented suppressions for the panel checker; every entry needs a reason
- **`scripts/check-secrets.sh`** — New: scans tracked files for InfluxDB tokens, Slack webhooks, secrets inlined in systemd units (`Environment="INFLUX_TOKEN=..."`), and private keys
- **`scripts/run-ci-checks.sh`** — New: runs every CI check locally; `--with-firmware` adds the PlatformIO compile

### Fixed

#### Firmware 2.5.0: Recovery Paths That Did Not Work
Found in the December 2026 code review. None of these show up while WiFi and InfluxDB are both healthy; all of them decide what happens when one is not. Not yet run on hardware: verified by host unit tests and by compiling both device types.
- **A board that booted without WiFi stayed half-initialised** (`firmware/src/main.cpp`) — the device ID, NTP, diagnostics, heartbeat, the OTA listener and the web server were all started inside `if (wifi.isConnected())` in `setup()` and never again. After a power cut where the sensor came up before the router, it joined the network minutes later with an empty `device_id` (so InfluxDB rejected every write), no OTA and nothing on port 80, until someone power-cycled it. Identity, heartbeat, diagnostics and NTP now start unconditionally; OTA, the web server and the boot report start the first time WiFi is up, whether that is in `setup()` or later from `loop()`
- **The offline queue lost a reading on every failed send** (`firmware/src/database_client.cpp`) — `drainQueue()` removed a reading from the queue before sending it and, on failure, only left a comment saying it would be re-queued. With WiFi up and the Pi down, each 5-minute cycle threw the oldest reading away. A reading now leaves the queue only after InfluxDB has accepted it (`core::drainRing`)
- **Readings were written at 1970 when NTP had not synced** — every point carried `time(nullptr)` whether or not the clock had been set. A point is now sent without a timestamp until the clock is valid, so InfluxDB stamps it on arrival; a queued reading taken before the sync is back-dated by its age once the clock is set. Applies to readings, heartbeats and diagnostic events
- **A write InfluxDB rejects was retried three times and then queued** — HTTP 400, 413 and 422 mean the payload is bad and can never succeed; they are now dropped at once. Everything else, including 401 and 5xx, is still retried and queued
- **Heartbeats used a stricter WiFi test than readings** (`firmware/src/heartbeat.cpp`) — a board that needs the IP fallback posted readings but no heartbeats, and showed as offline. Both now use `WIFI_IS_CONNECTED()`
- **`moisture=nan` could be posted** — equal air and water calibration values divided by zero. The reading now goes out with `raw_adc` and no `moisture` field

#### "Too Many Datapoints" on Long Time Ranges
- **`scripts/generate-dashboard.py`** (→ `soil-moisture-main.json`, `sensor-explorer.json`) — every trend query aggregated with a hard-coded `aggregateWindow(every: 5m)`, so any range past ~36 days returned more than Grafana's cap of 10× the panel width and was cut off with "A query returned too many datapoints and the results have been truncated" (keeping only the *oldest* slice). They now use `every: v.windowPeriod`, which Grafana derives from the time range and panel width, with a panel min interval of `5m` so short ranges still show every reading. A one-year view returns ~600 points per series
- **`rpi-health.json`** — CPU, memory/disk and temperature history: same fix (`every: 1m` → `v.windowPeriod`, min interval `1m`; these truncated after ~3.6 days on a half-width panel). "Data Ingestion Rate" counts per `v.windowPeriod` and scales the result back to readings per hour, min interval `1h`
- **`watering-history.json`** — "Moisture Trend with Watering Markers" trend query and the "Watering Events Timeline" final `aggregateWindow` use `v.windowPeriod` (min interval `5m` / `30m`). The watering-detection queries keep their fixed 5-minute interpolation, which the detection thresholds depend on
- **`scripts/check-grafana-panels.py`** — substitutes `v.windowPeriod` (it queries InfluxDB directly, where Grafana's `v` record does not exist), so the live panel checker does not report these panels as query errors
- **`scripts/upload-dashboard-to-pi.sh`** — still pointed at the Pi's old address (`192.168.99.134`) and could not reach it. It now defaults to `10.128.198.28` and accepts `PI_HOST=<ip>` for when the DHCP lease changes

#### Dashboard Panels That Could Never Return Data
- **`rpi-health.json` "Memory & Disk Usage History"** and **`system-health.json` "Raspberry Pi System Metrics"** — queried `_field == "memory_percent"`, but `system-metrics-collector.sh` writes `ram_percent`. Both now query `ram_percent`; the rpi-health field override matcher moved from `.*memory.*` to `.*ram.*` so the series is still labelled "Memory %"
- **`alerts-overview.json` "Active Critical Issues"** and **`sensor-details.json` "Diagnostic Events"** — filtered `sensor_diagnostics` on `_field == "severity" / "message" / "detail" / "event_type"`. None of those are fields: the firmware writes `event_reason`, `event_count`, `free_heap`, `rssi`, `queue_size`, and `event_type` is a *tag*. Both panels now read `event_reason` as the message and derive `severity` from the `event_type` tag, matching the classification already used by "Diagnostic Events: Critical vs Info"
- **`sensor-details.json` "Diagnostic Event Summary"** — counted `_field == "event_type"` (a tag, so always zero rows); now counts `event_count` grouped by the `event_type` tag
- **`tests/check-dashboard-panels.sh`** — had a duplicated `exit 0` / `fi` after the final block, so the script failed to parse and could never run
- **`firmware/lib/config-helpers.sh`** — added a `# shellcheck shell=bash` directive; it is sourced, not executed, so it has no shebang for ShellCheck to key off

#### Documentation
- **`README.md` InfluxDB schema** — `sensor_heartbeat` listed `queue_size`, which it does not write (`heartbeat_count` is the fourth field), and the `climate_reading` measurement was missing entirely

### Security
- **The InfluxDB admin token left in the working tree is gone.** v2.14.0 removed it from the systemd units but noted it still appeared in `rpi-setup/scripts/system-health-monitor.sh` and `docs/archive/RECOVERY_2026-05-20.md`. The script now reads `INFLUX_TOKEN` from the environment (systemd supplies it via the `EnvironmentFile=` line added to the unit `install-reliability.sh` generates; a manual run falls back to `/mnt/sensor-data/config/soil-alerts.env`) and skips the sensor check with an alert when it is unset. The archived report has the value redacted
- **`tests/test_last_updated.sh`** — had a second hardcoded InfluxDB token; it now requires `INFLUX_TOKEN` in the environment, like `test_influx_write.sh`
- **Both tokens are still in git history and must be rotated in InfluxDB.** `scripts/check-secrets.sh` now fails CI if either pattern comes back

#### No Passwords in a Public Repo
- **`rpi-setup/RECOVERY.md` no longer shows the InfluxDB first-run password** — the rebuild steps printed it twice; they now say to choose a new one. **The old value is still in git history, and this repository is public: if the running InfluxDB still uses it, change it.** Removing a value from the latest commit does not un-publish it
- **Removed `docs/reference/snapshots.txt`, `docs/reference/SNAPSHOTS.md` and `scripts/create-snapshots.sh`** — the first two published the view keys and delete keys of two never-expiring Grafana snapshots; the script wrote more of them next to itself with a hardcoded login. Those two snapshots should be deleted in Grafana (Dashboards → Snapshots)
- **No script falls back to Grafana's factory login any more** — ten scripts and config files carried `admin`/`admin` as a literal or a default, so every one of them would have broken the day the password was changed, which is a reason never to change it. Scripts now take the login from `scripts/lib/grafana-auth.sh`: `GRAFANA_USER`/`GRAFANA_PASSWORD` in the environment, else the same keys in `/mnt/sensor-data/config/panel-health.env`, else a clear error. `GRAFANA_PASS` is still accepted. `upload-dashboard-to-pi.sh` reads the env file on the Pi, and `deploy-watering-dashboard.sh` imports through it instead of carrying its own copy of the login. `install-panel-health-monitor.sh` asks for the password without echoing it and has no default
- **`rpi-setup/grafana-config/grafana.ini.override`** — the `admin_user`/`admin_password` lines are gone; Grafana only reads them when it first creates its database
- **Docs and skills** — every curl example that passed the factory login as a literal now reads `-u "$GRAFANA_USER:$GRAFANA_PASSWORD"`; `AGENTS.md` no longer names the home WiFi networks
- **`scripts/check-secrets.sh` knows seven more shapes** — firmware `WIFI_PASSWORD`/`OTA_PASSWORD`/`INFLUX_TOKEN` defines that are not placeholders, a literal `user:password` on a curl command, a Grafana admin password or default, InfluxDB first-run credentials, Grafana/Slack/GitHub/Cloudflare-tunnel tokens, and PKCS#8 private keys. `tests/test-check-secrets.sh` (new, 32 cases) proves each rule fires and each documented placeholder passes
- **Gitleaks in CI** — new job, pinned to 8.21.2 with a checksum, configured by `.gitleaks.toml`. It scans the working tree and the commits a pull request or push adds, so a secret that is committed and then removed again is caught before it reaches `main`. It does not scan the old history, which is handled by rotating what is in it

---

## [2.14.0] - 2026-08-23

### Added

#### Slack Notifications
- **`rpi-setup/scripts/check-soil-moisture.sh`** — New: alerts when a plant's soil moisture drops below 50%. Edge-triggered with hysteresis so a dry plant is not re-reported every 30 minutes: alerts once on crossing below the threshold, reminds at most once per 24h while still dry, and re-arms only after moisture climbs back above threshold + 5%. Readings older than 30 min are ignored (a silent sensor is a health problem, not a dry plant). Per-plant overrides via `thresholds.alert` in `sensors-config.json`
- **`rpi-setup/scripts/lib/influx-lib.sh`** — New: shared InfluxDB query + annotated-CSV parsing helpers
- **`rpi-setup/install-slack-notifications.sh`** — New: one-time setup. Prompts for the webhook and read token, stores both at mode 600, verifies InfluxDB access, sends a test message, installs and enables both timers
- **`rpi-setup/systemd/soil-moisture-check.{service,timer}`** — New: 30-minute moisture check
- **Whole-system outage detection** — `check-sensor-health.sh` now raises a single critical alert when InfluxDB is unreachable, the read token is rejected, or every sensor has gone silent; the per-sensor list is suppressed in that case since the shared cause is what matters
- **Dead-man switch support** — `--heartbeat-url` / `HEARTBEAT_URL` pings an external watchdog (e.g. healthchecks.io) after each successful check, covering the case the Pi cannot report itself: its own power or network loss
- **`docs/guides/SLACK_NOTIFICATIONS.md`** — New: setup, per-alert behaviour, tuning, and troubleshooting

### Fixed

#### Alerting Correctness
- **Offline detection was unreliable** — `check-sensor-health.sh` matched InfluxDB CSV with `grep "device_id,<id>"`, which depends on column ordering and never matches InfluxDB's standard output (where `device_id` follows `_value`). Every sensor could be reported offline. Replaced with header-driven, order-independent parsing in `influx-lib.sh`
- **Rate-limit window consumed by failed sends** — `send-slack-alert.sh` stamped its marker *before* attempting delivery, so a Slack outage silently suppressed the alert for the whole window. The marker is now written only after a confirmed 200
- **Rate-limit state lost on reboot** — markers moved from `/tmp` to `/mnt/sensor-data/slack-rate-limit`, so a boot loop cannot reset a 24h window and produce an alert storm
- **Malformed JSON payloads** — titles and messages are now JSON-escaped; a quote or backslash in a plant name previously broke the webhook payload
- **`--from-json` path was broken** — used `local` outside a function, which aborts under `set -e`
- **Climate sensors were never health-checked** — `sensor-8` and `sensor-9` (DHT22) are now included in offline detection via `climate_reading`
- **Sensor-ID prefix collisions** — substring matching meant `sensor-1` could match `sensor-10`; matching is now exact

### Changed
- **`rpi-setup/systemd/sensor-health-check.service`** — Now loads secrets from `EnvironmentFile=/mnt/sensor-data/config/soil-alerts.env` instead of a hardcoded `Environment="INFLUX_TOKEN=..."` line, runs from the git checkout rather than a copied `~/rpi-setup/scripts` directory, and declares `SuccessExitStatus=0 1 2` so a real alert is not logged as a unit failure
- **Down-alert rate limiting** — the suppression topic is derived from the *set* of offline sensors, so a persistent failure alerts once a day while an additional sensor failing alerts immediately instead of being masked
- **`scripts/send-slack-alert.sh`** — Added `--rate-limit-seconds` and `--dry-run`; replaced bash 4 associative arrays with `case` so the script runs under bash 3.2 as well

### Security
- **A live InfluxDB token was committed** in `rpi-setup/systemd/sensor-health-check.service` and `rpi-setup/systemd/system-metrics-collector.service` since commit `a136298`, in a public repository. Both units now load secrets from an `EnvironmentFile` under `/mnt/sensor-data/config/` (`soil-alerts.env` and `system-metrics.env` respectively) instead of a hardcoded `Environment="INFLUX_TOKEN=..."` line
- **`rpi-setup/install.sh`** — Stopped telling operators to add `INFLUX_TOKEN` to `/etc/environment`, which systemd units never read; it now points at `/mnt/sensor-data/config/system-metrics.env`
- **The token must be rotated in InfluxDB.** Removing it from the working tree does not remove it from git history, and the same token still appears in `rpi-setup/scripts/system-health-monitor.sh` and `docs/archive/RECOVERY_2026-05-20.md`

---

## [2.13.0] - 2026-08-02

### Fixed

#### Firmware — Power-Cycle Reliability (firmware v2.4.0, PR #20)
- **Static-IP false positive** — With `USE_STATIC_IP true`, `WiFi.localIP().isSet()` read true without a real WiFi association, so a sensor that booted before the router was ready "thought it was connected forever" and never reconnected (root cause of sensor-4/sensor-7 going permanently offline after a power reset). Fleet switched to **DHCP only**; all connectivity checks are now mode-aware via a `WIFI_IS_CONNECTED()` macro (`wifi_stability.h`)
- **Credential persistence** — `WiFi.persistent(false)` + `WiFi.disconnect(true)` could wipe SDK-stored credentials, making runtime `WiFi.reconnect()` a no-op. Now `persistent(true)`/`disconnect(false)`, and reconnects use explicit `WiFi.begin(WIFI_SSID, ...)`
- **Captive-portal dead-end** — With hardcoded credentials the blocking 180s `SoilSensor-Setup` portal is skipped entirely; failed boots hand off to the WiFi stability manager (5s→60s backoff, `ESP.restart()` after 10 failures)
- **`wifiStability.begin()`** now always runs, even when WiFi is down at boot

### Added

#### OTA Deployment (PR #20)
- **`firmware/platformio.ini`** — Split into `esp8266` (USB/esptool) and `esp8266-ota` (espota + auth) environments; OTA flashing no longer requires editing the file: `pio run -e esp8266-ota --target upload --upload-port <sensor-ip>`
- **`firmware/flash-all-ota.sh`** — Uses the `esp8266-ota` env and pins `DEVICE_TYPE_SOIL` per flash
- Entire 9-sensor fleet updated over the air (sensor-7 canary first) and verified healthy in InfluxDB

### Changed

#### Dashboards & Infrastructure
- **Grafana public hostname** renamed `grafana.owenmedeiros.com` → `soil.owenmedeiros.com` (PR #19)
- **System Status panel** — "Sensors Online" now counts only devices defined in `sensors-config.json` (device_id regex filter), uses a 10-minute heartbeat window, and shows the expected total in the display name (PR #20)
- **Sensor-details dashboard** default time range changed to 7d (PR #18)
- **Watering history dashboard** — Time Since Last Watered redesign (PR #17)

### Documentation
- **`AGENTS.md`** — Sensor table updated: adds previously undocumented **sensor-9** (guest-room DHT22 climate sensor, MAC `7c:87:ce:80:4d:36`), documents DHCP-only fleet and OTA update command
- **Skills** — `soil-sensor-firmware` (OTA workflow, v2.4.0 WiFi stability behavior) and `sensor-offline-troubleshooting` (static-IP root cause, MAC-based board identification, OTA reflash recovery) updated

---

## [2.12.3] - 2026-07-25

### Fixed

#### Watering History — Dashboard Cleanup
- **`grafana-dashboards/watering-history.json`** — Three fixes to the watering history dashboard:
  - **Moisture Trend trace labels** — Changed `byName` matchers to `byRegexp` for robustness; removed "Sensor N" prefix so legend shows just plant names ("Rubber Tree", "Monstera", etc.) instead of "Sensor 1 (Rubber Tree)"
  - **Time Since Last Watered** — Replaced 7 individual stat panels (one per sensor) with a single unified "Time Since Last Watered" panel; uses one Flux query for all sensors, `dtdurations` unit for readable output, and `"No event in 30d"` fallback. Panel count reduced from 11 to 5
  - **Watering Frequency heatmap** — Increased `cellGap` from 2 to 4, enabled `calculate: true` for proper data binning, removed `scaleDistribution: linear` that caused thin/misrendered cells

### Changed

#### Sensor Rename
- **`sensors-config.json`** — Renamed sensor-7 plant from "Basil - pot" to "Parsley"
- **`AGENTS.md`** — Updated sensor-7 reference to "Parsley"

---

## [2.12.2] - 2026-07-25

### Added

#### Watering History — Saturated & Not Working States
- **`grafana-dashboards/watering-history.json`** — Added two new states to the Watering Events Timeline (Panel 2) for sensors stuck at 100% moisture:
  - **Saturated (purple `#9C27B0`)** — Detected when sensor reports >= 99.5% moisture continuously for 30+ minutes (via Flux `stateDuration()`)
  - **Not Working (dark red `#B71C1C`)** — Detected when sensor is pinned at >= 99.5% for 24+ hours, indicating a likely hardware fault
- New state priority chain: not-working(6) > saturated(5) > offline(4) > noise(3) > watering(2) > dry(1) > normal(0)
- Value mappings and threshold steps added for states 5 and 6 in the state-timeline panel

---

## [2.12.1] - 2026-07-22

### Added

#### Per-Plant Moisture Panels
- **`scripts/generate-dashboard.py`** — New `create_single_plant_moisture_panel()` generates one single-trace moisture time series per plant, appended below the temperature/humidity block on the main dashboard. Each panel always shows exactly one plant (independent of the sensor dropdown), full width, with the plant's name used as the panel title and series display name for easy differentiation. Panels render in fixed sensor order (sensor-1 → sensor-7) and are config-driven from `sensors-config.json`.

### Changed

#### Agent Instructions
- **`AGENTS.md`** — Refactored into a lean index; detailed task-specific workflows moved into opencode skills under `.opencode/skills/` (`soil-sensor-firmware`, `grafana-dashboard-config`, `grafana-troubleshooting`, `sensor-offline-troubleshooting`, `rpi-server-ops`) that load automatically when a task matches.

### Fixed

#### Dashboard Generator Output Path
- **`scripts/generate-dashboard.py`** — Now writes to the repo-root `grafana-dashboards/soil-moisture-main.json` (the file `upload-dashboard-to-pi.sh` actually deploys) instead of `scripts/grafana-dashboards/`, fixing a mismatch where generated output was not the file being uploaded.

---

## [2.12.0] - 2026-06-28

### Added

#### Static IP Configuration
- **`config.h`** — Added `USE_STATIC_IP`, `STATIC_IP`, `STATIC_GATEWAY`, `STATIC_SUBNET`, `STATIC_DNS1`, `STATIC_DNS2` defines for boards that cannot obtain an address via DHCP (e.g., router MAC filtering, DHCP pool exhaustion)
- **`wifi_manager.cpp`** — Applies `WiFi.config()` with static IP before `WiFi.begin()` when `USE_STATIC_IP` is `true`; bypasses DHCP for reliable deployment on restricted networks

### Changed

#### WiFi Connection Reliability
- **`wifi_manager.cpp`** — Connection detection now uses `WiFi.localIP().isSet()` as fallback alongside `WiFi.status() == WL_CONNECTED` (handles ESP8266 revisions that return non-standard status codes like 7)
- **`wifi_stability.cpp`** — All 6 `WiFi.status()` checks (reconnect loop, `isHealthy()`, `getConnectedTime()`, `getDisconnectedTime()`, `printDiagnostics()` SSID/RSSI blocks) updated to use `WiFi.localIP().isSet()` fallback, preventing infinite reboot loops on affected hardware
- **`main.cpp`** — Serial WiFi status display uses `wifi.isConnected()` instead of raw `WiFi.status()` for consistency

#### Grafana Dashboard
- **Dashboard import script** — `upload-dashboard-to-pi.sh` now uses `jq` for proper JSON payload construction with Grafana folder ID targeting

### Fixed
- **WiFi status inconsistency** — `wifi_stability.cpp` used raw `WiFi.status()` while `wifi_manager.cpp` checked IP assignment; now consistent across all connection checks, eliminating a bug where the stability manager could trigger `ESP.restart()` on hardware with non-standard status codes

---

## [2.11.4] - 2026-06-28

### Changed
- **Sensor dropdown now shows plant names** — Changed Grafana variable from `query` type (raw `device_id` values) to `custom` type with static `text : value` options. Dropdown now displays "Rubber Tree", "Monstera", "Avocado" etc. instead of "sensor-1", "sensor-2". No firmware or InfluxDB changes required.

---

## [2.11.3] - 2026-06-21

### Added
- **Second climate sensor (sensor-9)** — DHT22 ambient temp/humidity installed in guest room with "Guest Room Climate" label in Grafana

### Changed
- **Sensor-8 renamed** — "Ambient Climate" → "Living Room Climate" for location-specific clarity
- **Grafana climate panels updated** — Ambient Temperature and Humidity stat/trend panels now show both climate sensors with distinct labels and colors
- **README.md** — Updated to reflect dual DHT22 climate sensors

---

## [2.11.2] - 2026-06-21

---

## [2.11.1] - 2026-06-21

### Changed

- **Repo reorganization** — Moved top-level scripts to `scripts/`, moved top-level docs to `docs/`, organized `docs/` into `archive/`, `guides/`, and `reference/` subdirectories; moved legacy standalone dashboard to `database/dashboard-24h.html`
- **Path references updated** — Updated `AGENTS.md`, `README.md`, and other docs to reference new file locations

---

## [2.11.0] - 2026-06-21

### Added

#### Watering Event Detection v2 — 5-State Timeline
- **5-state timeline** — Watering Events Timeline (Panel 2) now detects and displays 5 distinct states per sensor: Normal (green), Dry (red, <20% moisture), Watering (blue, ≥8% single-interval increase), Noise (orange, ≤-8% rapid drop), and Offline (gray, >15min reading gap).
- **Dual-threshold watering detection** — Fast watering (≥15%) and slow watering (≥8%, drip irrigation) detected separately in Moisture Trend markers (Panel 3).
- **Offline detection** — `elapsed()` function flags gaps >15 minutes between consecutive readings (3 missed 5-min intervals).
- **Plant name labels** — Timeline series labels now show plant names ("Rubber Tree", "Monstera") matching the main dashboard, using `byRegexp` field overrides.
- **State priority merging** — Uses `union()` with `aggregateWindow(fn: max)` to resolve overlapping states (Offline > Noise > Watering > Dry > Normal).

### Changed

#### Flux Query Infrastructure
- **Group key fixes** — All `group(columns: ["device_id"])` calls changed to `group(columns: ["device_id", "_field"])` to fix Grafana's "column _field needs to be in group key" error in multi-device panels.
- **interpolate.linear() compatibility** — Removed premature `group()` calls before `interpolate.linear()` which requires `_measurement` and `location` in the group key. Fixed in Panels 2, 3B, 3C, and 200.
- **Stat panel group key fix** — Removed bare `group()` (stripped all group keys) from sensor stat queries (Panels 101-107), which broke `interpolate.linear()`.
- **yield support** — Added `yield(name: "states")` to enable InfluxDB API compatibility with multiple variable assignments.

#### Grafana Dashboard Deployment
- **All dashboards in Soil Monitoring folder** — Moved all 7 dashboards from General to the `Soil Monitoring` folder via Grafana API. Provisioning directory at `/mnt/sensor-data/grafana/dashboards/` now manages all dashboards automatically.
- **Watering History dashboard** — Updated to version 8; all 11 panels verified healthy via automated checker.

### Fixed
- **Watering History dashboard** — All 10 data panels now return results (was: 0/10 healthy, all "No Data"). Root causes: `_field` missing from group key, `_measurement`/`location` missing for `interpolate.linear()`, bare `group()` stripping group keys.
- **Panel 2 query** — Redesigned from simple 2-state (watering/normal) to comprehensive 5-state timeline with offline, noise, and dry detection.
- **Panel 3 overlay markers** — Fixed interpolation queries B and C that silently failed due to incorrect group key.
- **Sensor stat panels** — Fixed `group()` stripping that prevented watering event queries from executing.

---

## [2.10.0] - 2026-06-19

### Added

#### Ambient Climate Sensor — DHT22/AM2302 (sensor-8)
- **New device type** — Compile-time `DEVICE_TYPE` switch in `config.h` selects `DEVICE_TYPE_SOIL` (capacitive probe on A0, sensors 1-7) or `DEVICE_TYPE_CLIMATE` (DHT22 on `DHT_PIN`=D2/GPIO4). Only one path compiles in, so the unused sensor adds no runtime cost.
- **DHT22 driver** — New `dht_sensor.{h,cpp}` (`DHTSensor` class) reading ambient temperature (°C and °F) and relative humidity, with NaN-retry handling for intermittent DHT reads.
- **`climate_reading` measurement** — New InfluxDB measurement with float fields `temperature_c`, `temperature_f`, `humidity` plus `uptime`/`rssi`/`free_heap` diagnostics. Tags: `device_id`, `location`. Kept separate from `sensor_reading` so the climate device never pollutes the soil-moisture dropdown or panels.
- **Climate send path** — `DatabaseClient::sendClimateReading()` / `buildClimateLineProtocol()` reuse the existing HTTP/retry logic (success on HTTP 204/200).
- **Offline queue support** — `QueuedReading` extended with climate fields; `drainQueue()` rebuilds the correct line protocol per reading type. Soil queue behavior unchanged.
- **Grafana panels** — Auto-generated **Ambient Temperature** and **Ambient Humidity** stat panels (plain number with °F / % units) plus °F and % time-series trend panels on the main dashboard.
- **Centralized config** — `sensors-config.json` gains a `climate_sensors` array and `grafana.climate_measurement`; `validate-config.py` validates climate sensors (optional, non-breaking); `generate-dashboard.py` renders the four climate panels.
- **sensor-8 deployed** — Living-room DHT22 at `192.168.99.182` (MAC `48:55:19:e6:6c:af`), verified end-to-end (serial → InfluxDB write confirmed).

### Changed
- **Firmware version** — Bumped to `2.3.0` (new DHT22 support).
- **DHT libraries** — Added `adafruit/DHT sensor library` and `adafruit/Adafruit Unified Sensor` to `platformio.ini`.
- **Documentation** — README, AGENTS.md, and dashboard guide updated for the soil/climate `DEVICE_TYPE` split and the new ambient panels.

### Technical Details
- Both firmware build paths (`DEVICE_TYPE_SOIL` and `DEVICE_TYPE_CLIMATE`) verified to compile; the default remains `DEVICE_TYPE_SOIL`, so reflashing the existing 7 soil sensors is unaffected.
- Temperature stored in both °C and °F in InfluxDB; the dashboard displays °F.
- DHT22 wiring: DATA→D2, VCC→3.3V, GND→GND (bare AM2302 needs a 10kΩ pull-up DATA↔VCC).

---

## [2.9.1] - 2026-06-14

### Added

#### Dashboard Visual Enhancements
- **Plant name display panels** — Large colored heading panels on Main Dashboard and Sensor Details showing selected plant name (e.g., "🌱 Rubber Tree" in green)
- **Dynamic color matching** — Panel background color matches sensor color from sensors-config.json configuration
- **Flux-based plant name mapping** — Uses if/else logic to map sensor IDs to plant names without requiring database queries

#### System Metrics Collection
- **Raspberry Pi metrics collector** — Installed system-metrics-collector.sh to capture CPU, RAM, disk, temperature, and uptime every 60 seconds
- **rpi_system_metrics measurement** — Posted to InfluxDB for Grafana visualization
- **systemd user timer** — Runs metrics collection as user service (system-metrics-collector.timer)

#### Documentation
- **Grafana datasource troubleshooting** — Added AGENTS.md section on datasource UID validation, health testing, and repair workflow
- **Panel health checker limitations** — Documented why check-grafana-panels.py may report false positives (queries InfluxDB directly, not through Grafana datasources)

### Changed

#### Dashboard Configuration
- **Main Dashboard template variable** — Changed default from "sensor-1" to "All" (shows all 7 sensors on load)
- **Main Dashboard includeAll** — Set to `true` with `allValue: ".*"` for regex-based filtering
- **Sensor Details template variable** — Removed "All" option, added sensors 5-7, defaults to sensor-1
- **Panel positioning** — Adjusted gridPos of all panels to accommodate plant name heading at top (y=0, h=3)

#### Datasource Migration
- **All dashboards** — Migrated from broken datasource `PB4A2C00F7BB2A2DA` (localhost:8086) to working datasource `cflk0i2e2nwu8d` (172.17.0.2:8086)
- **Grafana dashboard files** — Downloaded and saved fixed versions locally (rpi-health.json, system-health.json, alerts-overview.json, mobile-summary.json)

### Fixed

#### Critical Datasource Issues (v2.9.1)
- **Raspberry Pi Health dashboard** — All 12 panels now showing data (was: all panels "Connection Refused")
- **System Health Dashboard** — 9/11 panels healthy (was: all panels "Connection Refused")
- **Mobile Quick View** — 6/8 panels healthy (was: all panels "Connection Refused")
- **Alerts & Notifications** — 4/9 panels healthy (was: all panels "Connection Refused")

**Root Cause:**
- Dashboards used datasource `PB4A2C00F7BB2A2DA` pointing to `http://localhost:8086`
- InfluxDB runs on Docker IP `172.17.0.2:8086`, not localhost
- Grafana couldn't connect through misconfigured datasource
- Panel health checker reported false positives because it queries InfluxDB directly (not through Grafana datasources)

**Fix:**
- Changed all panels to use datasource `cflk0i2e2nwu8d` (points to correct Docker IP)
- Verified fix in browser (not just health checker)
- Downloaded fixed dashboards to local files

#### Panel Health Monitoring
- **RPI Uptime panel query** — Changed time range from -5m back to -1h (metrics written every 60s, -5m too narrow)
- **System metrics collector** — Installed missing script at ~/soil-sensor/scripts/system-metrics-collector.sh

### Technical Details

#### Affected Components
- **Datasource UID PB4A2C00F7BB2A2DA** — Broken (localhost:8086, connection refused)
- **Datasource UID cflk0i2e2nwu8d** — Working (172.17.0.2:8086, InfluxDB on Docker)
- **Dashboards fixed**: rpi-health-v1, system-health-v2, mobile-summary-v2, alerts-overview-v2
- **Dashboards already correct**: soil-moisture-main-v2, sensor-details-v2, watering-history-v1

#### Files Modified
- `generate-dashboard.py` — Added create_plant_name_panel() function, adjusted panel gridPos
- `grafana-dashboards/soil-moisture-main.json` — Regenerated with plant name panel
- `grafana-dashboards/sensor-details.json` — Added plant name panel, updated template variable
- `grafana-dashboards/rpi-health.json` — Fixed datasource UID
- `grafana-dashboards/system-health.json` — Fixed datasource UID
- `grafana-dashboards/alerts-overview.json` — Fixed datasource UID
- `grafana-dashboards/mobile-summary.json` — Fixed datasource UID
- `AGENTS.md` — Added Grafana datasource troubleshooting section
- `CHANGELOG.md` — This entry

---

## [2.9.0] - 2026-06-13

### Added

#### Grafana Panel Health Monitoring System
- **check-grafana-panels.py** — Python-based panel health checker (tests queries via Grafana API, detects "No Data" and query errors, outputs JSON/human-readable reports)
- **debug-grafana-query.sh** — Query extraction and debugging tool (extracts Flux queries from panels, tests against InfluxDB, provides fix suggestions)
- **repair-grafana-panels.sh** — Automated repair orchestrator (detects issues, logs to file, sends Slack alerts, optional auto-repair mode)
- **send-slack-alert.sh** — Generic Slack webhook integration (rate limiting, retry logic, severity levels: info/warning/error/critical)
- **grafana-panel-health.service/timer** — Systemd automation (runs every 5 minutes, starts 2 minutes after boot)
- **install-panel-health-monitor.sh** — One-command installer for Raspberry Pi (installs all components, configures systemd, sets up logging)

#### Enhanced Sensor Health Validation
- **check-sensor-health.sh enhancements** — Auto-detection from sensors-config.json (no manual sensor IDs), multi-timeframe checks (5min, 1h, 24h), data quality validation (stuck sensor detection via stddev)
- **Data quality metrics** — Standard deviation checks to detect frozen sensors, reading count validation per timeframe

#### Documentation
- **docs/TROUBLESHOOTING_NO_DATA.md** — Comprehensive 495-line troubleshooting runbook (step-by-step fixes for InfluxDB connection errors, "No Data" panels, query syntax errors, manual investigation workflow, diagnostic command reference)
- **AGENTS.md panel monitoring section** — Quick diagnosis commands, automated monitoring setup, common issue fixes, diagnostic command reference

### Changed

#### Monitoring & Alerting
- **Panel health monitoring** — Automated detection and alerting via Slack (5-minute intervals, proactive issue detection before users notice)
- **Sensor health checks** — Now auto-detects sensors from sensors-config.json instead of requiring manual IDs
- **Logging infrastructure** — New log file: `/mnt/sensor-data/logs/grafana-panel-issues.log` (persistent history of all panel issues)

#### Security
- **Slack webhook storage** — Secure file-based storage at `/mnt/sensor-data/config/slack_webhook_url` (chmod 600, not hardcoded in scripts)
- **InfluxDB token** — Embedded in systemd service environment (not exposed in logs or command-line arguments)

### Fixed

#### Monitoring Gaps
- **Silent panel failures** — Now detected automatically every 5 minutes (previously required manual dashboard checks)
- **Query errors** — Proactive detection with suggested fixes (InfluxDB connection errors, syntax errors, time range issues)
- **Sensor offline detection** — Enhanced to check multiple timeframes and data quality (not just last reading)

---

## [2.8.0] - 2026-06-11

### Added

#### System Recovery & Safety Tools
- **flash-ota-canary.sh** — Canary deployment script for safe OTA updates (tests 1 sensor first, monitors health for 10 minutes, then deploys to remaining sensors)
- **validate-config.sh** — Pre-flight firmware configuration validator (prevents DEVICE_ID conflicts, validates WiFi/InfluxDB settings, checks network connectivity)
- **system-metrics-collector.sh** — Bash-based Raspberry Pi metrics collector (CPU, RAM, disk, temperature, uptime posted to InfluxDB every 60 seconds)
- **install-system-metrics.sh** — One-command installer for system metrics collection with systemd timer
- **docker-compose.yml** — Docker Compose configuration for InfluxDB + Grafana with health checks and automatic restart
- **update-grafana-datasources.sh** — Script to migrate Grafana datasources from hardcoded IPs to container names

#### Documentation
- **RESTORATION_REPORT_2026-06-11.md** — Comprehensive system recovery report with timeline, lessons learned, and 13 robustness recommendations
- **SYSTEM_IMPROVEMENT_SUMMARY.md** — Session summary covering recovery process, new tools, workflows, and command reference
- **DOCKER_COMPOSE_MIGRATION.md** — Step-by-step guide for migrating from standalone Docker containers to Docker Compose
- **rpi-setup/FIX_GRAFANA_DATASOURCE.md** — Documentation of Docker container networking fix

#### Grafana Dashboard Enhancements
- **Raspberry Pi Uptime Panel** — Now functional with system metrics data (CPU %, temperature, RAM %, disk %, uptime in seconds)
- **System Health Monitoring** — rpi_system_metrics measurement tracks Raspberry Pi performance every 60 seconds

### Changed

#### Deployment Workflow
- **OTA deployment** — Now uses canary testing instead of simultaneous flashing of all sensors
- **Config validation** — Required before any firmware flash (validates DEVICE_ID_AUTO consistency, InfluxDB token, WiFi credentials)
- **Firmware backups** — Automatic backup creation before OTA deployment

#### Infrastructure
- **Grafana datasources** — Updated to use Docker container IP (172.17.0.2) instead of localhost for inter-container communication
- **System metrics collection** — Switched from Python to bash implementation (no dependencies required)

### Fixed

#### Critical Issues Resolved
- **Grafana "connection refused" error** — Fixed Docker container networking (datasources now use container IP instead of localhost)
- **Raspberry Pi Uptime panel** — Now displays data after installing system metrics collector
- **All 7 sensors recovered** — USB reflashed after bad OTA update on 2026-06-10 bricked all sensors
- **DEVICE_ID_AUTO conflict** — Config validator now prevents conflicting DEVICE_ID settings

#### Recovery from 2026-06-10 OTA Failure
- **Root cause** — Firmware with `DEVICE_ID_AUTO=true` but static `DEVICE_ID="sensor-7"` caused all sensors to fail boot
- **Impact** — All 7 sensors went offline simultaneously, required individual USB recovery
- **Resolution** — Each sensor USB flashed with `DEVICE_ID_AUTO=false` and unique device IDs (sensor-1 through sensor-7)
- **Prevention** — Created validate-config.sh to catch this exact scenario before deployment

### Deprecated

#### Unsafe Practices
- **Simultaneous OTA flashing** — flash-all-ota.sh now deprecated in favor of flash-ota-canary.sh
- **Manual config editing without validation** — All firmware changes should now go through validate-config.sh

### Security

#### Improvements Needed (Documented)
- **Grafana password** — Still using default admin/admin (change recommended)
- **InfluxDB token storage** — Currently in config.h plaintext (environment variable recommended)

---

## [2.7.0] - 2026-06-03

### Added

#### Centralized Sensor Configuration System
- **sensors-config.json** — Master configuration file for all sensor information (plant names, locations, IPs, MACs, colors, thresholds)
- **generate-dashboard.py** — Python script to auto-generate Grafana dashboards from config
- **validate-config.py** — Configuration validator with comprehensive error checking
- **upload-dashboard-to-pi.sh** — One-command dashboard deployment to Grafana
- **QUICK_REFERENCE.md** — Quick reference for common sensor management tasks (includes configuration guide)

#### Dashboard Improvements
- **Dynamic plant name display** — Large heading shows "🌱 [Plant Name]" when specific sensor selected
- **7-day default time window** — Changed from 24h to 7d for better trend visibility
- **Plant-only labels** — Removed room locations from labels (now shows just "Rubber Tree" instead of "Sensor 1 (Bed Room, Rubber Tree)")
- **Enhanced dropdown** — Dropdown shows plant names directly ("Rubber Tree" not "sensor-1")
- **Functional filtering** — Fixed dropdown filter to properly filter all panels when sensor selected

### Changed

#### Configuration Management
- **Dashboard generation** — Now automated via Python script instead of manual JSON editing
- **Single source of truth** — All sensor info centralized in sensors-config.json
- **Validation workflow** — Automatic validation runs before dashboard generation

#### Dashboard Layout
- **Added text panel** — New panel at top shows selected plant name
- **Adjusted panel positions** — All panels moved down to accommodate plant name header
- **Time window** — Default changed from "now-24h" to "now-7d"

### Fixed
- **Dropdown filter not working** — Added proper device_id filter to all panel queries
- **Missing plant identification** — Added dynamic plant name display for single-sensor view
- **Manual configuration pain points** — Eliminated need for manual JSON editing

---

## [2.6.0] - 2026-05-25

### Added

#### Plant Type Information
- **Plant names in dashboards** — Sensor labels now include plant type: "Sensor 1 (Bed Room, Rubber Tree)"
- **Updated sensor mapping** — All 7 sensors documented with plant types in AGENTS.md
- **Enhanced dashboard labels** — soil-moisture-main.json and sensor-details.json include plant information

#### Plant Inventory
- **sensor-1** (bed-room) — Rubber Tree
- **sensor-2** (living-room) — Monstera
- **sensor-3** (living-room) — Avocado (location corrected from guest-room)
- **sensor-4** (guest-room) — Basil - auk
- **sensor-5** (bed-room) — ZZ Plant
- **sensor-6** (living-room) — Ficus Elastica Ruby
- **sensor-7** (guest-room) — Basil - pot

#### Tooling
- **Dashboard update script** — `scripts/update_dashboard_plant_names.py` for automated plant name updates
- **Automated label generation** — Python script updates all sensor dropdowns with plant information

### Changed

#### Grafana Dashboards
- **soil-moisture-main.json** — Updated sensor dropdown with plant names for all 7 sensors
- **sensor-details.json** — Updated sensor variable with plant type labels
- **Dashboard description** — Changed from location-only to "Select sensor to view (with plant types)"

#### Documentation
- **AGENTS.md** — Updated ESP8266 Sensors section with plant types for each sensor
- **sensor-3 location** — Corrected location from guest-room to living-room
- **grafana-dashboards/README.md** — Version updated to 2.6.0 with new label format

### Fixed
- **sensor-3 location** — Corrected from guest-room to living-room in all documentation

---

## [2.5.0] - 2026-05-25

### Changed

#### Documentation
- **Communication guidelines** — Added critical instruction to AGENTS.md prohibiting validating language ("You're absolutely right!" etc.)
- **Professional objectivity** — Reinforced focus on direct, objective technical information without emotional validation

---

## [2.4.0] - 2026-05-25

### Added

#### Multi-Sensor Expansion (7 Sensors)
- **3 new sensors deployed** — sensor-5 (bed-room), sensor-6 (living-room), sensor-7 (guest-room)
- **Extended color palette** — Added purple (#B877D9), orange (#FF9830), cyan (#5DDBDB) for sensors 5-7
- **Enhanced dashboard support** — Updated soil-moisture-main.json with 7-sensor configuration
- **Sensor dropdown labels** — All 7 sensors now show proper labels: "Sensor X (Location)"
- **Radial gauge gradients** — Each new sensor has unique dark→bright color gradient (0% → 100%)
- **Trend plot colors** — All 7 sensors display with distinct, high-contrast colors
- **Clean tooltip labels** — Tooltips show "Sensor 5 (Bed Room)" instead of raw field names

#### Firmware Configuration
- **Sensor-5 configuration** — Device ID: sensor-5, Location: bed-room, IP: 192.168.99.89, MAC: 34:ab:95:16:51:d9
- **Sensor-6 configuration** — Device ID: sensor-6, Location: living-room, IP: 192.168.99.38, MAC: 48:3f:da:62:f9:07
- **Sensor-7 configuration** — Device ID: sensor-7, Location: guest-room, IP: 192.168.99.141, MAC: 84:cc:a8:a7:96:32

#### Documentation
- **Updated AGENTS.md** — Added all 7 sensors to system information with IPs, MACs, hardware details
- **Updated dashboard README** — Expanded color scheme documentation to include sensors 5-7 with gradients
- **Version updates** — Firmware v2.2.0, Dashboard v3, Documentation v2.4.0

### Changed

#### Grafana Dashboard (soil-moisture-main.json v3)
- **Sensor variable options** — Expanded from 4 to 7 sensors with location-tagged labels
- **Gauge panel overrides** — Added field overrides for sensors 5-7 with displayName and color thresholds
- **Trend plot overrides** — Added fixed colors and display names for sensors 5-7
- **Color distribution** — Improved visual distinction across 7 sensors for easier identification

#### System Scale
- **Multi-location coverage** — Now monitoring 7 sensors across 3 locations (bed-room: 2, living-room: 2, guest-room: 3)
- **Expanded capacity** — System proven to handle 7 concurrent sensors with stable WiFi and InfluxDB performance

### Fixed
- **Dashboard label consistency** — New sensors now display proper labels under radial gauges
- **Tooltip formatting** — Trend plot tooltips show human-readable labels instead of raw InfluxDB field names
- **Color matching** — Radial gauge colors now match trend plot colors (purple, orange, cyan)

---

## [2.3.0] - 2026-05-18

### Added

#### Raspberry Pi Enhanced Logging System
- **Startup logger** — Tracks boot reasons, filesystem corruption, kernel panics, USB mount status, service health
- **Boot event logging** — Logs every system boot with timestamp, uptime, boot reason, CPU temperature, service status
- **Grafana failure logging** — Dedicated log file for Grafana-specific failures with timestamps
- **Auto-reboot tracking** — Logs automatic reboot triggers to separate file
- **Log rotation** — Prevents 12GB log files (daily for health-monitor, monthly for startup logs)
- **Installation script** — One-command deployment via `install-logging.sh`
- **Comprehensive logging documentation** — `rpi-setup/LOGGING_README.md` with viewing logs, understanding boot reasons, troubleshooting

#### Grafana Dashboards
- **Raspberry Pi uptime panel** — Main dashboard now displays server uptime in top status bar (next to "Last Updated")
- **System uptime visibility** — Quick visibility into Raspberry Pi stability and reboot frequency

#### Documentation
- **Enhanced Grafana troubleshooting** — AGENTS.md updated with detailed Grafana failure recovery steps
- **System information accuracy** — Corrected username (omedeiro), IP addresses, file paths in AGENTS.md
- **Logging system reference** — Complete documentation of boot tracking, health monitoring, log rotation

### Changed

#### Raspberry Pi Monitoring
- **Health monitor improvements** — Enhanced error handling with fallback to prevent I/O errors
- **Large log rotation** — Automatically rotates existing 12GB health-monitor.log during install
- **Grafana-specific logging** — Separate log file for Grafana failures instead of mixed with general health checks

#### Dashboard Layout
- **soil-moisture-main.json v2** — Added Raspberry Pi uptime panel, improved top status bar
- **Version bump** — Dashboard schema version updated to v2

### Fixed

#### Incident Response (2026-05-18)
- **Root cause identified** — 18.5-hour Grafana outage caused by unclean shutdown at May 17 23:58:54
- **Filesystem corruption** — Dirty bit detected, fsck recovery triggered at boot
- **Silent failure** — Grafana exited cleanly (exit 0), systemd didn't auto-restart due to `Restart=on-failure`
- **Health monitor I/O errors** — 12GB log file caused write failures, preventing logging
- **No reboot tracking** — REBOOT_LOG path defined but file never created

#### System Reliability
- **Startup logger service** — Now captures all future boot events with detailed diagnostics
- **Log file management** — Log rotation prevents disk space exhaustion
- **Enhanced visibility** — Boot reasons, filesystem issues, service failures now tracked automatically

---

## [2.2.0] - 2026-05-17

### Added

#### Grafana Dashboards
- **6 dedicated dashboards** replacing single monolithic dashboard:
  - `soil-moisture-main.json` — Main overview with all sensors (tags: overview, sensors)
  - `sensor-details.json` — Individual sensor deep-dive (tags: sensors, diagnostics)
  - `system-health.json` — ESP8266 diagnostics and events (tags: diagnostics, system)
  - `alerts-overview.json` — Critical alerts and notifications (tags: alerts, monitoring)
  - `mobile-summary.json` — Mobile-optimized quick view (tags: mobile, overview)
  - `rpi-health.json` — Raspberry Pi system metrics (tags: system, server)
- **High-contrast color scheme** per sensor:
  - Sensor-1: Green (#73BF69)
  - Sensor-2: Yellow (#F2CC0C)
  - Sensor-3: Blue (#5794F2)
  - Sensor-4: Red (#FF6B6B)
- **Moisture gauge color gradients** — Dark to bright within each sensor's color family (0% dry → 100% wet)
- **Consistent sensor labels** — "Sensor 1 (Bed Room)" format with dropdown selection
- **Anonymous Grafana access** — View-only dashboards without login (Viewer role)
- **Dashboard provisioning** — Auto-reload from `/mnt/sensor-data/grafana/dashboards/` every 10 seconds
- **Automated panel testing** — `tests/check-dashboard-panels.sh` verifies all panels return data

#### Raspberry Pi Monitoring
- **System metrics collector** — Python script monitoring CPU, RAM, disk, temperature every 60 seconds
- **New InfluxDB measurement** — `rpi_system_metrics` with 12 fields (cpu_percent, cpu_temp, ram_percent, etc.)
- **systemd service** — `system-metrics-collector.service` with embedded InfluxDB token
- **Pi health dashboard** — `rpi-health.json` visualizing all Raspberry Pi metrics

#### Documentation
- **configure-grafana.sh** — Script to enable anonymous access with one command
- **Expanded README.md** — v2.2.0 features, 6 dashboards, system metrics, OTA updates
- **CHANGELOG.md** — This file

### Changed

#### Dashboard Improvements
- **Fixed "Last Updated" panel** — Now correctly converts InfluxDB nanoseconds to milliseconds (`/1000000`)
- **Fixed health score query** — Changed from `distinct() |> count()` to `group() |> count() |> group() |> count()`, now shows 100% (was 25%)
- **Fixed offline sensors stat** — Removed broken `findRecord()`, now shows correct count
- **Fixed diagnostic panels** — Corrected `event_type` tag vs field usage, removed non-existent `severity` field
- **Fixed Raspberry Pi field names** — `cpu_temp` (was `temperature`), `ram_percent` (was `memory_percent`)
- **Cleaned up dashboard tags** — Reduced from 3-4 per dashboard to exactly 2, total 8 unique tags
- **Removed time references from panel titles** — No more "(24h)" or "(12h)", titles adapt to selected time window
- **Sensor dropdown labels** — Shows "Sensor 1 (Bed Room)" instead of "sensor-1"
- **Location filtering** — All dashboards filter out 'backyard' location
- **Diagnostic event categorization** — "Critical vs Info Events" panel using map() to categorize event types

#### System Reliability
- **systemd service User config** — Changed from `pi` to `root` (pi user doesn't exist on system)
- **InfluxDB auto-restart** — Added `Restart=always` and `RestartSec=10` to systemd override
- **INFLUX_TOKEN in service file** — Embedded token in `system-metrics-collector.service` for reliability

### Fixed
- **Dashboard panel queries** — 31 panels verified working, 8 healthy "NO DATA" states, 16 skipped (Grafana variables)
- **Diagnostic logs panel** — Now uses correct fields (`event_reason`, `free_heap`, `rssi`) with pivot on event_type tag
- **Repurposed severity panel** — Changed "Diagnostic Events by Severity" to "Critical vs Info Events" with working categorization
- **Table panel pivots** — Fixed schema errors in complex join queries (2 known issues remain, non-critical)
- **Sensor uptime panel** — Shows ESP8266 uptime correctly (not Raspberry Pi uptime)
- **Last Updated relative time** — Shows "a few seconds ago" using Grafana's dateTimeFromNow unit

### Infrastructure
- **Git tag v2.2.0** — Tagged commit `54f91c6` on `feature/system-stability-improvements` branch
- **Dashboard deployment** — All 6 dashboards deployed to Pi at `/mnt/sensor-data/grafana/dashboards/`
- **Dashboard provisioning config** — Created `/mnt/sensor-data/grafana/provisioning/dashboards/dashboards.yml` with 10s updateInterval

### Incident Response
- **2026-05-17 10:38:35 EDT** — USB storage disconnect, 9-second outage
  - InfluxDB auto-restarted at 10:50:43 EDT
  - Grafana auto-restarted at 10:51:15 EDT
  - All services restored with no data loss

---

## [2.1.0] - 2026-05-15

### Added

#### Firmware
- **Hardware watchdog** — 8-second ESP8266 hardware watchdog prevents infinite loops
- **OTA updates** — Flash firmware remotely via WiFi (password stored in `firmware/src/secrets.h`, gitignored)
- **Heartbeat system** — 60-second telemetry with uptime, free heap, WiFi RSSI, queue status
- **Diagnostic events system** — Tracks crashes, WiFi events, InfluxDB errors in dedicated measurement
- **WiFi stability improvements** — Exponential backoff reconnect (5s → 60s), automatic retry, max TX power
- **New InfluxDB measurements**:
  - `sensor_heartbeat` — 60-second health telemetry
  - `sensor_diagnostics` — On-demand event tracking with event_type tag
- **Diagnostic event types**:
  - `boot_complete` — Clean boot detected
  - `crash_detected` — Crash on previous boot
  - `wifi_disconnect` — WiFi connection lost
  - `wifi_reconnect_success` — WiFi restored
  - `wifi_reconnect_failed` — Reconnect attempts exhausted
  - `queue_overflow` — Offline queue full
  - `heap_low_warning` — RAM critically low
  - `influxdb_error` — Database POST failed
  - `system_restart` — Manual or watchdog restart

#### Source Files
- `firmware/src/heartbeat.h/.cpp` — 60-second health telemetry
- `firmware/src/diagnostics.h/.cpp` — Event tracking and categorization
- `firmware/src/wifi_stability.h/.cpp` — Enhanced reconnection logic

### Changed
- **Firmware version** — Updated to v2.1.0 in `config.h`
- **WiFi reconnection strategy** — Changed from 3-attempt fixed to exponential backoff (10 attempts, 5s → 60s)
- **Boot diagnostics** — Now shows crash detection status and clean boot confirmation
- **Serial output** — Enhanced with `✅`, `⚠️`, `✓`, `✗` symbols for better readability
- **InfluxDB response validation** — Expects HTTP 204 (not 201) for successful writes

### Fixed
- **WiFi stability on power loss** — Hardware watchdog prevents hangs during reconnection
- **Queue drain blocking** — Non-blocking drain (max 10s per loop, max 5 readings)
- **Memory leaks** — Fixed heap fragmentation in WiFi reconnection logic

---

## [2.0.0] - 2026-05-10

### Added
- **Multi-sensor support** — Unlimited ESP8266 sensors with unique `DEVICE_ID`
- **InfluxDB 2.x backend** — Time-series database on Raspberry Pi 5
- **Grafana dashboard** — Live visualization with gauges, charts, filtering
- **WiFi captive portal** — WiFiManager for easy credential setup
- **Offline reading queue** — Buffer up to 20 readings during network outages
- **NTP time sync** — UTC timestamps for all readings
- **Raspberry Pi installer** — One-command setup script (`rpi-setup/install.sh`)
- **Automated backups** — Daily systemd timer at 3:00 AM
- **Health monitoring** — systemd service monitoring InfluxDB/Grafana

### Infrastructure
- **Raspberry Pi 5** — Dedicated server with 256GB USB storage
- **InfluxDB 2.7.12** — Pinned version (v2.9+ has ARM64 issues)
- **systemd services** — Auto-start, health monitoring, backups
- **UFW firewall** — Ports 22, 8086, 3000 open

### Initial Release Features
- ESP8266 firmware with PlatformIO
- Capacitive soil moisture sensor support
- WiFi stability with scan-before-connect
- In-memory ring buffer (50 readings)
- Local HTTP server (optional)
- Sensor calibration via HTTP API
- InfluxDB line protocol integration

---

## Version Numbering

- **Firmware versions** (e.g., v2.1.0) — Incremented for ESP8266 code changes
- **System versions** (e.g., v2.2.0) — Incremented for infrastructure/dashboard changes
- Firmware and system versions may diverge (current: firmware v2.1.0, system v2.2.0)

---

[2.2.0]: https://github.com/omedeiro/soil-sensor/compare/v2.1.0...v2.2.0
[2.1.0]: https://github.com/omedeiro/soil-sensor/compare/v2.0.0...v2.1.0
[2.0.0]: https://github.com/omedeiro/soil-sensor/releases/tag/v2.0.0
