# Slack Notifications

Alerting for the soil monitoring system. Three conditions are reported to a
Slack channel via an Incoming Webhook.

| # | Condition | Checked | Alert frequency |
|---|-----------|---------|-----------------|
| 1 | A plant's soil moisture drops below 50% | every 30 min | once per dry-out, reminder every 24h |
| 2 | A sensor stopped logging | every 10 min | once per outage (after two failed checks), reminder every 24h |
| 3 | The whole system is down | every 10 min | once per outage (after two failed checks), reminder every 24h |

## Setup

One command on the Raspberry Pi:

```bash
cd ~/soil-sensor && git pull && ./rpi-setup/install-slack-notifications.sh
```

It prompts for a Slack webhook URL and an InfluxDB read token, verifies both,
sends a test message, and enables the systemd timers.

To create the webhook: <https://api.slack.com/apps> → your app → **Incoming
Webhooks** → *Add New Webhook to Workspace* → pick the channel.

### Verify it is actually armed

Installing the alerts and *having* the alerts are not the same thing — an
SD-card rebuild or a fresh checkout leaves the scripts in place but the timers
gone, and nothing complains. On 2026-09-10 the whole sensor fleet went silent
for 10h45m without an alert for exactly this reason: none of the timers were
installed on the Pi.

```bash
./rpi-setup/install-health-timers.sh --check     # read-only, no sudo
```

It reports, per unit, whether the file is in `/etc/systemd/system` and whether
the timer is enabled *and* active, plus whether the webhook and
`soil-alerts.env` exist. Exit status is 1 if anything is missing.

Run it with no arguments to fix what it found:

```bash
./rpi-setup/install-health-timers.sh
```

Unlike `install-slack-notifications.sh`, this one prompts for nothing: it
reuses the existing webhook, seeds `soil-alerts.env` from the read token in
`panel-health.env` when it is missing, dry-runs both checks, and only then
installs and enables the four units. It needs `sudo` for that last step, and
is safe to re-run.

## How each alert behaves

### 1. Soil moisture below 50%

`rpi-setup/scripts/check-soil-moisture.sh`

Edge-triggered with hysteresis, so a dry plant does not generate an alert
every 30 minutes:

* Crossing below 50% alerts **once**.
* While it stays dry, it is re-alerted at most once every 24h (`--reminder-hours`).
* Once it climbs back above **55%** (threshold + `--hysteresis`) the plant is
  re-armed, so the next dry-out alerts immediately.

A plant is judged on the **mean of its readings from the last 30 minutes**
(`--max-age-minutes`), not on the latest one, so a single noisy sample neither
raises an alert nor re-arms one. A sensor with no reading in that window is
skipped: a silent sensor is a health problem, reported by alert #2, not a dry
plant.

Multiple dry plants are combined into a single message. Each plant keeps its
own 24 hour reminder clock: an alert for one plant does not postpone the
reminder for another.

**Per-plant thresholds.** A plant that likes it wetter can override the global
value in `sensors-config.json`:

```json
{ "id": "sensor-4", "plant": "Micro Greens", "thresholds": { "alert": 60 } }
```

The global default is set by `--threshold` in
`rpi-setup/systemd/soil-moisture-check.service`.

### 2. A sensor stopped logging

`rpi-setup/scripts/check-sensor-health.sh`

A sensor is "down" after 15 minutes of silence (`--alert-minutes`). Both soil
sensors and the DHT22 climate sensors (`sensor-8`, `sensor-9`) are checked.

Each sensor is tracked on its own, the same way plants are:

* A sensor must be silent on **two checks in a row** (`--confirm-checks`) before
  it alerts, so one late reading is not an outage. With checks every 10 minutes
  that is 25 to 35 minutes after its last reading.
* A sensor that is confirmed down alerts **once, straight away**, even when
  other sensors are already down. The message lists everything that is down
  and marks the new one.
* While anything stays down, one reminder per day (`--rate-limit-seconds`)
  lists everything that is still down.
* When a sensor logs again it is announced and its state is cleared. If it
  fails again an hour later, that is a new outage and alerts again.

| Run | Offline | Result |
|-----|---------|--------|
| 1 | sensor-3 | nothing yet (first failed check) |
| 2 | sensor-3 | **alert sent** |
| 3 | sensor-3 | quiet (already alerted) |
| 4 | sensor-3, sensor-5 | nothing yet for sensor-5 |
| 5 | sensor-3, sensor-5 | **alert sent**, sensor-5 marked new |
| 6 | sensor-5 | "Sensors Recovered" for sensor-3, still down: 1 |
| 7 | none | "Sensors Recovered", all logging |
| 8, 9 | sensor-3 | **alert sent** on run 9 (a new outage) |

Before December 2026 the state was keyed on the *set* of offline sensors and
kept for 24 hours, so run 9 above was silent.

### 3. The whole system is down

Also `check-sensor-health.sh`. Raised as a **critical** alert when any of:

* InfluxDB fails its health check or is not listening
* The read token is rejected (query returns non-200)
* InfluxDB is fine but **every** sensor has gone silent — typically a WiFi,
  router, or power outage

When this fires, the per-sensor list is suppressed: the shared cause is what
matters. Like a sensor outage it must be seen on two checks in a row, alerts
once, repeats once a day while it lasts, and is followed by a "System
Recovered" message.

## Important: the Pi cannot report its own death

Alerts 1–3 all run *on the Raspberry Pi*. If the Pi loses power, loses network,
or its SD card fails, nothing is left running to send a Slack message. The
alerts will simply go quiet.

Covering that requires an external watchdog. `check-sensor-health.sh` supports a
dead-man switch: it pings a URL after every successful check, and an outside
service alerts you when the pings stop.

1. Create a free check at <https://healthchecks.io> with a period of 20 minutes
   and a grace time of 10 minutes, and connect it to Slack.
2. Add its ping URL to `/mnt/sensor-data/config/soil-alerts.env`:
   ```
   HEARTBEAT_URL=https://hc-ping.com/your-uuid-here
   ```
3. `sudo systemctl restart sensor-health-check.timer`

## Operating

```bash
# Timer status
systemctl list-timers 'soil-*' 'sensor-*'

# Live logs
journalctl -u soil-moisture-check -u sensor-health-check -f

# Preview alerts without sending anything
cd ~/soil-sensor && set -a && . /mnt/sensor-data/config/soil-alerts.env && set +a
./rpi-setup/scripts/check-soil-moisture.sh --dry-run
./rpi-setup/scripts/check-sensor-health.sh --dry-run

# Force an alert through the rate limit (for testing)
./scripts/send-slack-alert.sh --severity info --message "test" --no-rate-limit
```

### Tuning

Edit the `ExecStart` line in the relevant unit, then
`sudo systemctl daemon-reload`:

| Want | Change |
|------|--------|
| Different moisture threshold | `--threshold 45` in `soil-moisture-check.service` |
| Alert sooner on a dead sensor | `--alert-minutes 30` in `sensor-health-check.service` |
| More/less frequent down alerts | `--rate-limit-seconds 43200` (12h) |
| No "recovered" messages | add `--no-recovery-notice` |
| Check moisture more often | `OnUnitActiveSec=` in `soil-moisture-check.timer` |

## Exit codes

Both check scripts use the same convention:

| Code | Meaning |
|------|---------|
| 0 | Healthy |
| 1 | Plants dry / sensors offline (alert sent) |
| 2 | InfluxDB error — system down (alert sent) |
| 3 | Configuration error (no token, missing config) |

The systemd units declare `SuccessExitStatus=0 1 2`, so a real alert does not
show up as a failed unit.

## Files

| Path | Purpose |
|------|---------|
| `scripts/send-slack-alert.sh` | Webhook sender: severity, rate limiting, retries |
| `rpi-setup/scripts/lib/influx-lib.sh` | Shared InfluxDB query + CSV parsing |
| `rpi-setup/scripts/check-soil-moisture.sh` | Alert #1 |
| `rpi-setup/scripts/check-sensor-health.sh` | Alerts #2 and #3 |
| `rpi-setup/install-slack-notifications.sh` | One-time setup (interactive) |
| `rpi-setup/install-health-timers.sh` | Audit (`--check`) / re-install just the timers, non-interactive |
| `rpi-setup/systemd/soil-moisture-check.{service,timer}` | 30-min moisture timer |
| `rpi-setup/systemd/sensor-health-check.{service,timer}` | 10-min health timer |

### Secrets and state (never in git)

| Path | Mode | Contents |
|------|------|----------|
| `/mnt/sensor-data/config/slack_webhook_url` | 600 | Slack webhook URL |
| `/mnt/sensor-data/config/soil-alerts.env` | 600 | `INFLUX_TOKEN`, URLs, `HEARTBEAT_URL` |
| `/mnt/sensor-data/monitor-state/` | — | `dry-<id>.state` per dry plant, `down-<id>.state` per sensor that is down, `miss-<id>.state` while a failure is unconfirmed, `system-down.state` |
| `/mnt/sensor-data/slack-rate-limit/` | — | Rate-limit markers for other callers of `send-slack-alert.sh` (the two checks above keep their own state) |

State lives on `/mnt/sensor-data` rather than `/tmp` deliberately: a reboot must
not reset a 24-hour suppression window, or a boot loop would produce an alert
storm.

## Troubleshooting

**No messages arriving.** Check the webhook is valid:
```bash
./scripts/send-slack-alert.sh --message "test" --no-rate-limit --verbose
```
Exit 1 = config error, 2 = rate limited, 3 = delivery failed after 3 attempts
(each attempt gives up after 20 seconds, so a webhook that never answers cannot
hold a check open).

**Alerts stopped after one message.** Expected for a persistent condition: one
alert, then one reminder a day. The state is in:
```bash
ls -l /mnt/sensor-data/monitor-state/
```
Delete a `down-<id>.state` or `dry-<id>.state` file to make that sensor or
plant alert again on the next check.

**"Sensor Not Logging" for a sensor that is fine.** The sensor may be posting
under a different `device_id` than the one in `sensors-config.json`. Compare:
```bash
./rpi-setup/scripts/check-sensor-health.sh --verbose
```

**Rate-limit markers never expire.** A marker is only rewritten on a successful
send, so a failed delivery does not silently consume the window. Old topic files
are harmless but can be cleared with
`find /mnt/sensor-data/slack-rate-limit -mtime +30 -delete`.
