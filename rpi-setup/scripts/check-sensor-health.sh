#!/bin/bash
#
# check-sensor-health.sh
# Detects sensors that have stopped logging, and whole-system outages, and
# reports them to Slack.
#
# Three distinct conditions are recognised:
#
#   1. SYSTEM DOWN   - InfluxDB is unreachable/unauthorised, or every single
#                      sensor has gone silent. Sent as a critical alert; the
#                      per-sensor list is suppressed because the shared cause
#                      is what matters.
#   2. SENSOR DOWN   - One or more (but not all) sensors stopped logging.
#   3. RECOVERY      - Something that was previously down is reporting again.
#
# Alerting is EDGE-TRIGGERED, per sensor, the same way check-soil-moisture.sh
# works per plant:
#   * A failure must be seen on --confirm-checks consecutive runs (default 2)
#     before it alerts, so one missed reading or an InfluxDB restart is not
#     an outage.
#   * A sensor that is confirmed down alerts once, straight away, even if
#     other sensors are already down.
#   * While anything stays down, one reminder per --rate-limit-seconds lists
#     everything that is still down.
#   * Recovery clears that sensor's state. If it fails again an hour later,
#     that is a new outage and alerts again. (State used to be keyed on the
#     set of offline sensors and kept for a day, so down, recovered, down
#     again was silent.)
#
# Both soil sensors (sensor_reading/moisture) and climate sensors
# (climate_reading/humidity) are checked.
#
# Usage:
#   ./check-sensor-health.sh [OPTIONS]
#

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/influx-lib.sh
source "${SCRIPT_DIR}/lib/influx-lib.sh"

# ── Configuration ────────────────────────────────────────────────────────────
SENSORS_CONFIG="${SENSORS_CONFIG:-/home/omedeiro/soil-sensor/sensors-config.json}"
STATE_DIR="${MONITOR_STATE_DIR:-}"
SLACK_SCRIPT="${SLACK_SCRIPT:-}"

ALERT_THRESHOLD_MINUTES=15
LOOKBACK_HOURS=24
RATE_LIMIT_SECONDS=86400      # reminder cadence while something stays down
CONFIRM_CHECKS=2              # consecutive failed checks before alerting
CHECK_QUALITY=false
ENABLE_NOTIFICATIONS=false
NOTIFY_RECOVERY=true
DRY_RUN=false
VERBOSE=false
SLACK_TOPIC="sensor-health"
HEARTBEAT_URL="${HEARTBEAT_URL:-}"

GREEN='\033[92m'; YELLOW='\033[93m'; RED='\033[91m'; BLUE='\033[94m'; RESET='\033[0m'

usage() {
    cat << EOF
Usage: $0 [OPTIONS]

Detect sensors that stopped logging and whole-system outages, and alert Slack
once per outage, with a reminder per day while it lasts.

OPTIONS:
    --alert-minutes N      Consider a sensor down after N minutes of silence
                           (default: 15)
    --lookback-hours N     How far back to look for a last reading (default: 24)
    --rate-limit-seconds N Reminder cadence while something stays down
                           (default: 86400 = 1/day)
    --confirm-checks N     Alert only after N consecutive failed checks
                           (default: 2; 1 alerts on the first failure)
    --check-quality        Enable data quality validation (stuck sensors)
    --notify               Send Slack notifications
    --no-recovery-notice   Do not send "recovered" notifications
    --slack-topic TOPIC    Base rate-limit topic (default: sensor-health)
    --heartbeat-url URL    Ping this URL on every successful check (dead-man
                           switch, e.g. healthchecks.io) so an external service
                           can detect the Pi itself going offline
    --dry-run              Show what would be sent without sending
    --verbose              Show detailed output
    --help                 Show this help message

CONFIGURATION:
    INFLUX_TOKEN must be set (read permission on the sensor-readings bucket).
    Sensors are auto-detected from: \$SENSORS_CONFIG

EXIT CODES:
    0   All sensors healthy
    1   One or more sensors offline
    2   InfluxDB connection error (system down)
    3   Configuration error
EOF
    exit 0
}

log_info() { [[ "$VERBOSE" == "true" ]] && echo -e "[$(date +'%H:%M:%S')] ${BLUE}INFO:${RESET} $*" >&2 || true; }
log_error() { echo -e "[$(date +'%H:%M:%S')] ${RED}ERROR:${RESET} $*" >&2; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --alert-minutes)      ALERT_THRESHOLD_MINUTES="$2"; shift 2 ;;
        --lookback-hours)     LOOKBACK_HOURS="$2"; shift 2 ;;
        --rate-limit-seconds) RATE_LIMIT_SECONDS="$2"; shift 2 ;;
        --confirm-checks)     CONFIRM_CHECKS="$2"; shift 2 ;;
        --check-quality)      CHECK_QUALITY=true; shift ;;
        --notify)             ENABLE_NOTIFICATIONS=true; shift ;;
        --no-recovery-notice) NOTIFY_RECOVERY=false; shift ;;
        --slack-topic)        SLACK_TOPIC="$2"; shift 2 ;;
        --heartbeat-url)      HEARTBEAT_URL="$2"; shift 2 ;;
        --dry-run)            DRY_RUN=true; ENABLE_NOTIFICATIONS=true; shift ;;
        --verbose)            VERBOSE=true; shift ;;
        --help)               usage ;;
        *) log_error "Unknown option: $1"; usage ;;
    esac
done

# ── Locate helpers ───────────────────────────────────────────────────────────
if [[ -z "$SLACK_SCRIPT" ]]; then
    for candidate in \
        "$(cd "$SCRIPT_DIR/../.." 2>/dev/null && pwd)/scripts/send-slack-alert.sh" \
        "/home/omedeiro/soil-sensor/scripts/send-slack-alert.sh"; do
        [[ -x "$candidate" ]] && { SLACK_SCRIPT="$candidate"; break; }
    done
fi

if [[ -z "$STATE_DIR" ]]; then
    if [[ -d /mnt/sensor-data ]]; then
        STATE_DIR="/mnt/sensor-data/monitor-state"
    else
        STATE_DIR="/tmp/soil-monitor-state"
    fi
fi
mkdir -p "$STATE_DIR" 2>/dev/null || { log_error "Cannot create state dir: $STATE_DIR"; exit 3; }

[[ "$CONFIRM_CHECKS" =~ ^[1-9][0-9]*$ ]] || { log_error "--confirm-checks must be a positive integer"; exit 3; }

NOW=$(date -u +%s)

# ── State ────────────────────────────────────────────────────────────────────
# One small file per condition, so each sensor is tracked on its own:
#   down-<id>.state      epoch of the last alert that listed this sensor
#   miss-<id>.state      consecutive failed checks, while not yet confirmed
#   system-down.state    epoch of the last system-down alert
#   miss-system.state    consecutive system-down checks, while not yet confirmed
# Dry runs read state and never write it.
SYSTEM_DOWN_STATE="${STATE_DIR}/system-down.state"
SYSTEM_MISS_STATE="${STATE_DIR}/miss-system.state"

read_number() {     # read_number FILE -> its integer content, or 0
    local n=0
    [[ -f "$1" ]] && n=$(cat "$1" 2>/dev/null)
    [[ "$n" =~ ^[0-9]+$ ]] || n=0
    echo "$n"
}

write_state() {     # write_state FILE VALUE
    [[ "$DRY_RUN" == "true" ]] && return 0
    printf '%s\n' "$2" > "$1"
}

clear_state() {     # clear_state FILE...
    [[ "$DRY_RUN" == "true" ]] && return 0
    rm -f "$@"
}

# The pre-per-sensor state file. Its content cannot be mapped onto the new
# files, so anything down at upgrade time alerts once more and is then tracked.
clear_state "${STATE_DIR}/sensors-down.state"

# ── Notification helper ──────────────────────────────────────────────────────
# Returns 0 only when Slack accepted the message (or would have, in a dry
# run). Callers stamp state on 0 and leave it alone otherwise, so a Slack
# outage delays an alert instead of swallowing it.
send_alert() {
    local severity=$1 title=$2 message=$3 topic=$4

    if [[ "$ENABLE_NOTIFICATIONS" != "true" ]]; then
        return 1
    fi
    if [[ -z "$SLACK_SCRIPT" || ! -x "$SLACK_SCRIPT" ]]; then
        log_error "send-slack-alert.sh not found or not executable"
        return 1
    fi

    # --no-rate-limit: when to alert is decided here, from the state files.
    local args=(--severity "$severity" --title "$title" --message "$message"
                --topic "$topic" --no-rate-limit)
    [[ "$DRY_RUN" == "true" ]] && args+=(--dry-run)

    "$SLACK_SCRIPT" "${args[@]}"
    local rc=$?
    if [[ $rc -eq 0 ]]; then
        echo -e "${GREEN}✓ Slack notification sent${RESET}"
    else
        echo -e "${YELLOW}⚠ Slack delivery failed (rc=$rc) - will retry next run${RESET}"
    fi
    return $rc
}

# Report a total outage and exit. Alerts once it has been seen on
# CONFIRM_CHECKS consecutive runs, then reminds once per RATE_LIMIT_SECONDS.
system_down() {
    local reason=$1 detail=$2
    local message="${reason}\\n\\n${detail}\\n\\nSensor data is not being collected."

    echo ""
    echo -e "${RED}✗ SYSTEM DOWN: ${reason}${RESET}"
    echo "  $detail"

    if [[ -f "$SYSTEM_DOWN_STATE" ]]; then
        local elapsed=$((NOW - $(read_number "$SYSTEM_DOWN_STATE")))
        if [[ $elapsed -ge $RATE_LIMIT_SECONDS ]]; then
            send_alert "critical" "Soil Monitoring System Still Down" "$message" \
                "${SLACK_TOPIC}-system-down" && write_state "$SYSTEM_DOWN_STATE" "$NOW"
        else
            echo -e "${BLUE}· Already alerted $(human_age "$elapsed") ago${RESET}"
        fi
    else
        local misses=$(( $(read_number "$SYSTEM_MISS_STATE") + 1 ))
        if [[ $misses -ge $CONFIRM_CHECKS ]]; then
            # Keep the miss count until the alert is delivered, so a failed
            # send is retried on the next run instead of starting over.
            write_state "$SYSTEM_MISS_STATE" "$misses"
            if send_alert "critical" "Soil Monitoring System Down" "$message" \
                    "${SLACK_TOPIC}-system-down"; then
                write_state "$SYSTEM_DOWN_STATE" "$NOW"
                clear_state "$SYSTEM_MISS_STATE"
            fi
        else
            write_state "$SYSTEM_MISS_STATE" "$misses"
            echo -e "${BLUE}· Failed check ${misses} of ${CONFIRM_CHECKS}; alerting if the next one fails too${RESET}"
        fi
    fi
    exit 2
}

# ── Preconditions ────────────────────────────────────────────────────────────
[[ -z "$INFLUX_TOKEN" ]] && { log_error "INFLUX_TOKEN not set"; exit 3; }
command -v jq > /dev/null 2>&1 || { log_error "'jq' not found (sudo apt-get install jq)"; exit 3; }
[[ -f "$SENSORS_CONFIG" ]] || { log_error "Sensors config not found: $SENSORS_CONFIG"; exit 3; }

# Portable RFC3339 -> epoch seconds (GNU date on the Pi, BSD date on macOS).
rfc3339_to_epoch() {
    local ts=${1%%.*}
    ts=${ts%Z}
    date -u -d "${ts}Z" +%s 2>/dev/null \
        || date -u -j -f "%Y-%m-%dT%H:%M:%S" "$ts" +%s 2>/dev/null \
        || echo 0
}

human_age() {
    local secs=$1
    if   [[ $secs -lt 3600 ]]; then echo "$((secs / 60))m"
    elif [[ $secs -lt 86400 ]]; then echo "$((secs / 3600))h $(((secs % 3600) / 60))m"
    else echo "$((secs / 86400))d $(((secs % 86400) / 3600))h"
    fi
}

echo "════════════════════════════════════════════════════════════"
echo "Sensor Health Check - $(date +'%Y-%m-%d %H:%M:%S')"
echo "════════════════════════════════════════════════════════════"
echo "InfluxDB:        $INFLUX_URL"
echo "Bucket:          $INFLUX_BUCKET"
echo "Alert Threshold: ${ALERT_THRESHOLD_MINUTES} minutes of silence"
echo "Alert after:     ${CONFIRM_CHECKS} consecutive failed check(s); reminder every $((RATE_LIMIT_SECONDS / 3600))h"
echo ""

# ── 1. Is the monitoring system itself alive? ────────────────────────────────
if ! influx_reachable; then
    system_down "InfluxDB is unreachable at ${INFLUX_URL}" \
        "The database did not answer its health check. Grafana dashboards will show No Data."
fi
echo -e "${GREEN}✓ InfluxDB Connection: OK${RESET}"

# ── 2. Fetch the last reading for every sensor ───────────────────────────────
FLUX="union(tables: [
  from(bucket: \"${INFLUX_BUCKET}\")
    |> range(start: -${LOOKBACK_HOURS}h)
    |> filter(fn: (r) => r._measurement == \"sensor_reading\" and r._field == \"moisture\"),
  from(bucket: \"${INFLUX_BUCKET}\")
    |> range(start: -${LOOKBACK_HOURS}h)
    |> filter(fn: (r) => r._measurement == \"climate_reading\" and r._field == \"humidity\")
])
  |> group(columns: [\"device_id\"])
  |> last()
  |> keep(columns: [\"device_id\", \"_time\", \"_value\"])"

if ! CSV=$(influx_query "$FLUX"); then
    system_down "InfluxDB query failed" \
        "The health check could not read from the '${INFLUX_BUCKET}' bucket. This usually means an invalid or expired read token."
fi
echo -e "${GREEN}✓ Token Validation: OK${RESET}"
echo ""

LAST_SEEN=$(influx_csv_extract "$CSV" device_id _time _value)

# ── 3. Evaluate each configured sensor ───────────────────────────────────────
THRESHOLD_SECONDS=$((ALERT_THRESHOLD_MINUTES * 60))

# One record per configured sensor: id <TAB> online|offline <TAB> label <TAB> detail
RECORDS=""
OFFLINE_COUNT=0
ONLINE_COUNT=0
TOTAL_COUNT=0

echo "Sensor Status (silent for more than ${ALERT_THRESHOLD_MINUTES} min = down)"
echo "────────────────────────────────────────────────────────────"

while IFS=$'\t' read -r id label kind; do
    [[ -z "$id" ]] && continue
    TOTAL_COUNT=$((TOTAL_COUNT + 1))

    row=$(printf '%s\n' "$LAST_SEEN" | awk -F'\t' -v d="$id" '$1 == d {print; exit}')

    if [[ -z "$row" ]]; then
        OFFLINE_COUNT=$((OFFLINE_COUNT + 1))
        RECORDS+="${id}"$'\t'"offline"$'\t'"${label}"$'\t'"no data in ${LOOKBACK_HOURS}h"$'\n'
        echo -e "  ${RED}✗${RESET} $id ($label) [$kind] - NO DATA in last ${LOOKBACK_HOURS}h"
        continue
    fi

    ts=$(printf '%s' "$row" | cut -f2)
    epoch=$(rfc3339_to_epoch "$ts")
    age=$((NOW - epoch))
    [[ $age -lt 0 ]] && age=0

    if [[ $epoch -eq 0 ]]; then
        echo -e "  ${YELLOW}?${RESET} $id ($label) - unparseable timestamp: $ts"
        ONLINE_COUNT=$((ONLINE_COUNT + 1))
        RECORDS+="${id}"$'\t'"online"$'\t'"${label}"$'\t'""$'\n'
        continue
    fi

    if [[ $age -gt $THRESHOLD_SECONDS ]]; then
        OFFLINE_COUNT=$((OFFLINE_COUNT + 1))
        RECORDS+="${id}"$'\t'"offline"$'\t'"${label}"$'\t'"last reading $(human_age $age) ago"$'\n'
        echo -e "  ${RED}✗${RESET} $id ($label) [$kind] - silent for $(human_age $age)"
    else
        ONLINE_COUNT=$((ONLINE_COUNT + 1))
        RECORDS+="${id}"$'\t'"online"$'\t'"${label}"$'\t'""$'\n'
        echo -e "  ${GREEN}✓${RESET} $id ($label) [$kind] - last reading $(human_age $age) ago"
    fi
done < <(jq -r '
    ((.sensors // [])[]         | [.id, .plant, "soil"]    | @tsv),
    ((.climate_sensors // [])[] | [.id, .label, "climate"] | @tsv)
' "$SENSORS_CONFIG")

if [[ $TOTAL_COUNT -eq 0 ]]; then
    log_error "No sensors found in $SENSORS_CONFIG"
    exit 3
fi

echo ""
echo "Summary"
echo "────────────────────────────────────────────────────────────"
echo -e "${GREEN}✓ Online:${RESET}  ${ONLINE_COUNT}/${TOTAL_COUNT} sensors"
[[ $OFFLINE_COUNT -gt 0 ]] && echo -e "${RED}✗ Offline:${RESET} ${OFFLINE_COUNT}/${TOTAL_COUNT} sensors"
echo "════════════════════════════════════════════════════════════"

# ── 4. Whole-system outage: every sensor has gone silent ─────────────────────
if [[ $OFFLINE_COUNT -eq $TOTAL_COUNT ]]; then
    system_down "All ${TOTAL_COUNT} sensors have stopped logging" \
        "InfluxDB is reachable but no sensor has reported in over ${ALERT_THRESHOLD_MINUTES} minutes. Likely causes: WiFi/router outage, power loss to the sensors, or an InfluxDB write-token problem."
fi

# ── 5. Data quality (optional) ───────────────────────────────────────────────
if [[ "$CHECK_QUALITY" == "true" ]]; then
    echo ""
    echo "Data Quality Validation (stuck sensors, last 1h)"
    echo "────────────────────────────────────────────────────────────"

    Q_FLUX="from(bucket: \"${INFLUX_BUCKET}\")
  |> range(start: -1h)
  |> filter(fn: (r) => r._measurement == \"sensor_reading\" and r._field == \"moisture\")
  |> group(columns: [\"device_id\"])
  |> aggregateWindow(every: 5m, fn: mean, createEmpty: false)
  |> stddev()
  |> keep(columns: [\"device_id\", \"_value\"])"

    if Q_CSV=$(influx_query "$Q_FLUX"); then
        while IFS=$'\t' read -r qid qstd; do
            [[ -z "$qid" ]] && continue
            if awk -v s="$qstd" 'BEGIN { exit !(s == s + 0 && s < 0.5) }' 2>/dev/null; then
                echo -e "  ${YELLOW}⚠${RESET} $qid: potentially stuck (stddev $qstd)"
            else
                echo -e "  ${GREEN}✓${RESET} $qid: normal variation (stddev $qstd)"
            fi
        done < <(influx_csv_extract "$Q_CSV" device_id _value)
    else
        echo -e "  ${YELLOW}⚠ Unable to check data quality${RESET}"
    fi
fi

# ── 6. Notify ────────────────────────────────────────────────────────────────
# Reaching this point means the database answered and at least one sensor is
# logging, so a previous system-wide outage is over.
clear_state "$SYSTEM_MISS_STATE"
if [[ -f "$SYSTEM_DOWN_STATE" ]]; then
    echo ""
    if [[ "$NOTIFY_RECOVERY" == "true" ]]; then
        send_alert "success" "Soil Monitoring System Recovered" \
            "The database is answering and ${ONLINE_COUNT} of ${TOTAL_COUNT} sensors are logging again." \
            "${SLACK_TOPIC}-recovered" || true
    fi
    clear_state "$SYSTEM_DOWN_STATE"
fi

DOWN_LINES=""        # every confirmed-down sensor, for the alert body
DOWN_IDS=""          # their ids, to stamp after a delivered alert
DOWN_COUNT=0
NEW_COUNT=0          # confirmed on this run
REMINDER_DUE=false   # something has been down for a full reminder period
PENDING_COUNT=0      # offline, but not for CONFIRM_CHECKS runs yet
RECOVERED_LINES=""
RECOVERED_COUNT=0

while IFS=$'\t' read -r id status label detail; do
    [[ -z "$id" ]] && continue
    down_file="${STATE_DIR}/down-${id}.state"
    miss_file="${STATE_DIR}/miss-${id}.state"

    if [[ "$status" == "online" ]]; then
        clear_state "$miss_file"
        if [[ -f "$down_file" ]]; then
            RECOVERED_COUNT=$((RECOVERED_COUNT + 1))
            RECOVERED_LINES+="  • ${id} (${label})\\n"
            # Forget the outage, so the next one is new and alerts again.
            clear_state "$down_file"
        fi
        continue
    fi

    if [[ -f "$down_file" ]]; then
        elapsed=$((NOW - $(read_number "$down_file")))
        [[ $elapsed -ge $RATE_LIMIT_SECONDS ]] && REMINDER_DUE=true
        DOWN_LINES+="  • ${id} (${label}) — ${detail}\\n"
    else
        misses=$(( $(read_number "$miss_file") + 1 ))
        write_state "$miss_file" "$misses"
        if [[ $misses -lt $CONFIRM_CHECKS ]]; then
            PENDING_COUNT=$((PENDING_COUNT + 1))
            echo -e "${BLUE}· ${id}: failed check ${misses} of ${CONFIRM_CHECKS}; alerting if the next one fails too${RESET}"
            continue
        fi
        NEW_COUNT=$((NEW_COUNT + 1))
        DOWN_LINES+="  • ${id} (${label}) — ${detail} (new)\\n"
    fi
    DOWN_COUNT=$((DOWN_COUNT + 1))
    DOWN_IDS+="${id} "
done <<< "$RECORDS"

if [[ $NEW_COUNT -gt 0 || "$REMINDER_DUE" == "true" ]]; then
    echo ""
    verb="has"; [[ $DOWN_COUNT -gt 1 ]] && verb="have"
    title="Sensor Not Logging"
    [[ $NEW_COUNT -eq 0 ]] && title="Sensor Still Not Logging"
    message="${DOWN_COUNT} of ${TOTAL_COUNT} sensors ${verb} stopped logging:\\n${DOWN_LINES}\\nNo data received for more than ${ALERT_THRESHOLD_MINUTES} minutes."

    if send_alert "warning" "$title" "$message" "${SLACK_TOPIC}-down"; then
        # The message listed every sensor that is down, so all of them start a
        # fresh reminder period. Nothing is stamped when the send fails.
        for id in $DOWN_IDS; do
            write_state "${STATE_DIR}/down-${id}.state" "$NOW"
            clear_state "${STATE_DIR}/miss-${id}.state"
        done
    fi
elif [[ $DOWN_COUNT -gt 0 ]]; then
    echo ""
    echo -e "${BLUE}· ${DOWN_COUNT} sensor(s) still down, already alerted (next reminder within $((RATE_LIMIT_SECONDS / 3600))h)${RESET}"
fi

if [[ $RECOVERED_COUNT -gt 0 && "$NOTIFY_RECOVERY" == "true" ]]; then
    echo ""
    rverb="is"; [[ $RECOVERED_COUNT -gt 1 ]] && rverb="are"
    if [[ $((DOWN_COUNT + PENDING_COUNT)) -eq 0 ]]; then
        tail_line="All ${TOTAL_COUNT} sensors are logging."
    else
        tail_line="Still not logging: $((DOWN_COUNT + PENDING_COUNT)) of ${TOTAL_COUNT}."
    fi
    send_alert "success" "Sensors Recovered" \
        "${RECOVERED_COUNT} sensor(s) ${rverb} logging again:\\n${RECOVERED_LINES}\\n${tail_line}" \
        "${SLACK_TOPIC}-recovered" || true
fi

# ── 7. Dead-man heartbeat ────────────────────────────────────────────────────
# Pinged only on a completed check. If the Pi loses power or network, the ping
# stops and the external watchdog raises the alert that this host cannot.
if [[ -n "$HEARTBEAT_URL" && "$DRY_RUN" != "true" ]]; then
    if curl -fsS --max-time 10 --retry 2 "$HEARTBEAT_URL" > /dev/null 2>&1; then
        log_info "Heartbeat ping sent"
    else
        log_error "Heartbeat ping failed: $HEARTBEAT_URL"
    fi
fi

[[ $OFFLINE_COUNT -gt 0 ]] && exit 1
exit 0
