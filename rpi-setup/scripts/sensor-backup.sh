#!/bin/bash
#
# sensor-backup.sh
# Nightly backup of everything needed to rebuild the soil-sensor Pi:
#
#   1. InfluxDB          influx backup (all buckets, users, tokens)
#   2. System archive    Grafana's database, /mnt/sensor-data/config (tokens,
#                        webhook), the Cloudflare tunnel credentials, the
#                        compose file and /etc/default/grafana-server
#   3. CSV export        last 30 days, readable without InfluxDB (non-fatal)
#   4. Off-device copy   restic, when RESTIC_REPOSITORY is configured
#   5. Restore check     weekly: the new backup is restored into a scratch
#                        bucket and counted (restore-influxdb.sh --verify)
#   6. Heartbeat         BACKUP_HEARTBEAT_URL is pinged only when all of the
#                        above succeeded, so an external service can notice a
#                        night with no backup
#
# Fails LOUDLY: any step that fails sends a Slack alert and exits non-zero so
# systemd records the failure. A silent backup failure went unnoticed for three
# months in Aug 2026; that is what the exit codes and the alert prevent.
#
# Steps 1 to 3 write to /mnt/sensor-data/backups, which is the same USB drive
# as the live data. That protects against a bad upgrade or a corrupted
# database, not against losing the drive. Only step 4 does that.
#
# Configuration: environment, or KEY=value lines in
# /mnt/sensor-data/config/backup.env (chmod 600; the systemd unit loads it):
#
#   INFLUX_ADMIN_TOKEN     operator token (falls back to INFLUX_TOKEN in
#                          panel-health.env)
#   RESTIC_REPOSITORY      e.g. sftp:user@nas:/backups/soil-sensor or
#                          s3:https://<account>.r2.cloudflarestorage.com/<bucket>
#   RESTIC_PASSWORD_FILE   file holding the repository password (chmod 600)
#   AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, B2_ACCOUNT_ID, B2_ACCOUNT_KEY
#                          credentials for the repository, if it needs them
#   BACKUP_HEARTBEAT_URL   pinged on success (e.g. a healthchecks.io check)
#   BACKUP_VERIFY          weekly (default, on Sundays) | always | never
#
# Usage:
#   sudo ./sensor-backup.sh
#
# Exit codes: 0 backup complete, 1 a step failed (already alerted)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

BACKUP_DIR="${BACKUP_DIR:-/mnt/sensor-data/backups}"
CONFIG_DIR="${CONFIG_DIR:-/mnt/sensor-data/config}"
GRAFANA_DATA_DIR="${GRAFANA_DATA_DIR:-/mnt/sensor-data/grafana/data}"
INFLUX_ORG="${INFLUX_ORG:-soil-monitoring}"
INFLUX_BUCKET="${INFLUX_BUCKET:-sensor-readings}"
INFLUX_HOST="${INFLUX_HOST:-http://localhost:8086}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"
RESTIC_PROBE_TIMEOUT="${RESTIC_PROBE_TIMEOUT:-120}"      # seconds: is the repository there?
RESTIC_BACKUP_TIMEOUT="${RESTIC_BACKUP_TIMEOUT:-2400}"   # seconds: the upload itself
TIMESTAMP=$(date +%Y%m%d_%H%M%S)

# Files outside CONFIG_DIR and Grafana that a rebuild needs. Missing ones are
# skipped: not every Pi has all of them.
if [ -n "${BACKUP_EXTRA_PATHS:-}" ]; then
    read -r -a EXTRA_PATHS <<< "$BACKUP_EXTRA_PATHS"
else
    EXTRA_PATHS=(
        /etc/cloudflared
        /home/omedeiro/.cloudflared
        /etc/default/grafana-server
        /home/omedeiro/soil-sensor/rpi-setup/docker-compose.yml
        /home/omedeiro/soil-sensor/system-metrics.env
    )
fi

log() { echo "[$(date +'%Y-%m-%d %H:%M:%S')] $1"; }

# The script is installed to /usr/local/bin, so the repo's helpers are looked
# up in the places they can be.
find_helper() {     # find_helper NAME OVERRIDE CANDIDATE...
    local override=$2
    shift 2
    if [ -n "$override" ]; then
        [ -x "$override" ] && echo "$override"
        return
    fi
    local candidate
    for candidate in "$@"; do
        [ -x "$candidate" ] && { echo "$candidate"; return; }
    done
}

ALERT_SCRIPT=$(find_helper alert "${SLACK_SCRIPT:-}" \
    "$SCRIPT_DIR/../../scripts/send-slack-alert.sh" \
    /home/omedeiro/soil-sensor/scripts/send-slack-alert.sh \
    /usr/local/bin/send-slack-alert.sh)
RESTORE_SCRIPT=$(find_helper restore "${RESTORE_SCRIPT:-}" \
    "$SCRIPT_DIR/restore-influxdb.sh" \
    /home/omedeiro/soil-sensor/rpi-setup/scripts/restore-influxdb.sh \
    /usr/local/bin/restore-influxdb.sh)

alert() {       # alert SEVERITY TITLE MESSAGE [extra send-slack-alert args]
    local severity=$1 title=$2 message=$3
    shift 3
    if [ -z "$ALERT_SCRIPT" ]; then
        log "  (no send-slack-alert.sh found: this was not sent to Slack)"
        return 1
    fi
    # Its own rate-limit directory: this runs as root, and creating the shared
    # one as root would lock the alert checks (which run as omedeiro) out of it.
    RATE_LIMIT_DIR="$BACKUP_DIR/.alert-state" \
        "$ALERT_SCRIPT" --severity "$severity" --title "$title" --message "$message" "$@" \
        > /dev/null 2>&1 || { log "  (Slack alert could not be sent)"; return 1; }
}

fail() {
    log "✗ $1"
    alert critical "Soil sensor backup FAILED" "$1" --no-rate-limit
    exit 1
}

read_var() {  # read_var <file> <key>
    [ -r "$1" ] || return 1
    grep -m1 "^$2=" "$1" 2>/dev/null | cut -d= -f2- | tr -d '"'"'"''
}

# Take a setting from the environment, else from backup.env, and export it.
setting() {   # setting KEY
    local key=$1 value
    value="${!key:-}"
    [ -n "$value" ] || value="$(read_var "$CONFIG_DIR/backup.env" "$key")"
    [ -n "$value" ] && export "$key=$value"
    return 0
}

log "═══════════════════════════════════════"
log "Starting soil-sensor backup"
log "═══════════════════════════════════════"

# ---------------------------------------------------------------- preflight
command -v influx >/dev/null 2>&1 \
    || fail "influx CLI not installed on the host. Install it with rpi-setup/install-influx-cli.sh"

for key in RESTIC_REPOSITORY RESTIC_PASSWORD_FILE AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY \
           B2_ACCOUNT_ID B2_ACCOUNT_KEY BACKUP_HEARTBEAT_URL BACKUP_VERIFY; do
    setting "$key"
done
BACKUP_VERIFY="${BACKUP_VERIFY:-weekly}"

INFLUX_TOKEN="${INFLUX_ADMIN_TOKEN:-}"
[ -n "$INFLUX_TOKEN" ] || INFLUX_TOKEN="$(read_var "$CONFIG_DIR/backup.env" INFLUX_ADMIN_TOKEN)"
[ -n "$INFLUX_TOKEN" ] || INFLUX_TOKEN="$(read_var "$CONFIG_DIR/panel-health.env" INFLUX_TOKEN)"
[ -n "$INFLUX_TOKEN" ] \
    || fail "No InfluxDB token found (checked \$INFLUX_ADMIN_TOKEN, backup.env, panel-health.env)"
# Passed to the CLI through the environment, not --token, so it does not show
# in the process list.
export INFLUX_TOKEN

curl -fsS -m 10 "$INFLUX_HOST/health" >/dev/null 2>&1 \
    || fail "InfluxDB is not responding at $INFLUX_HOST"

# Backups hold tokens and the tunnel credentials: owner only.
if ! { mkdir -p "$BACKUP_DIR" && chmod 700 "$BACKUP_DIR"; }; then
    fail "Cannot create $BACKUP_DIR"
fi

# ---------------------------------------------------------------- 1. InfluxDB
TARGET="$BACKUP_DIR/influx_$TIMESTAMP"
log "Creating InfluxDB backup..."
influx backup "$TARGET" --host "$INFLUX_HOST" --org "$INFLUX_ORG" 2>&1 \
    || fail "influx backup failed (target: $TARGET)"

# A zero-exit backup that produced nothing is still a failed backup. A real
# one always contains a manifest.
if [ ! -d "$TARGET" ] || ! ls "$TARGET"/*.manifest >/dev/null 2>&1; then
    fail "influx backup reported success but $TARGET has no manifest"
fi
log "✓ InfluxDB backup: $TARGET ($(du -sh "$TARGET" | cut -f1))"

# ---------------------------------------------------------- 2. system archive
ARCHIVE="$BACKUP_DIR/system_$TIMESTAMP.tar.gz"
STAGING=$(mktemp -d "$BACKUP_DIR/.staging.XXXXXX") || fail "Cannot create a staging directory in $BACKUP_DIR"
trap 'rm -rf "$STAGING"' EXIT

log "Collecting Grafana and configuration..."
INCLUDED=()

# Grafana keeps dashboards, datasources, users and alert rules in one SQLite
# file. sqlite3's .backup takes a consistent copy while Grafana is writing;
# a plain cp is the fallback and is right in practice for a quiet database.
if [ -f "$GRAFANA_DATA_DIR/grafana.db" ]; then
    mkdir -p "$STAGING/grafana"
    if command -v sqlite3 >/dev/null 2>&1 \
        && sqlite3 "$GRAFANA_DATA_DIR/grafana.db" ".backup '$STAGING/grafana/grafana.db'" 2>/dev/null; then
        :
    else
        cp "$GRAFANA_DATA_DIR/grafana.db" "$STAGING/grafana/grafana.db" \
            || fail "Could not copy $GRAFANA_DATA_DIR/grafana.db"
    fi
    INCLUDED+=("grafana.db")
else
    log "⚠ $GRAFANA_DATA_DIR/grafana.db not found: Grafana is NOT in this backup"
fi

if [ -d "$CONFIG_DIR" ]; then
    mkdir -p "$STAGING/config"
    cp -a "$CONFIG_DIR/." "$STAGING/config/" || fail "Could not copy $CONFIG_DIR"
    INCLUDED+=("config/")
fi

for path in "${EXTRA_PATHS[@]}"; do
    [ -e "$path" ] || continue
    dest="$STAGING/files$(dirname "$path")"
    if ! { mkdir -p "$dest" && cp -a "$path" "$dest/"; }; then
        fail "Could not copy $path"
    fi
    INCLUDED+=("$path")
done

if [ ${#INCLUDED[@]} -eq 0 ]; then
    fail "Nothing found for the system archive (Grafana database, $CONFIG_DIR and the tunnel credentials are all missing)"
fi

( umask 077; tar -czf "$ARCHIVE" -C "$STAGING" . ) || fail "Could not write $ARCHIVE"
rm -rf "$STAGING"
trap - EXIT
log "✓ System archive: $ARCHIVE ($(du -sh "$ARCHIVE" | cut -f1)): ${INCLUDED[*]}"

# ------------------------------------------------------------- 3. CSV export
CSV="$BACKUP_DIR/export_$TIMESTAMP.csv"
log "Exporting last 30 days to CSV..."
if influx query \
    --host "$INFLUX_HOST" \
    --org "$INFLUX_ORG" \
    "from(bucket: \"$INFLUX_BUCKET\")
     |> range(start: -30d)
     |> pivot(rowKey:[\"_time\"], columnKey: [\"_field\"], valueColumn: \"_value\")" \
    --raw > "$CSV" 2>/dev/null && [ -s "$CSV" ]; then
    log "✓ CSV export: $CSV ($(du -sh "$CSV" | cut -f1))"
else
    # Non-fatal: the native backup above is the real safety net.
    log "⚠ CSV export produced no data (non-fatal)"
    rm -f "$CSV"
fi

# -------------------------------------------------------------- retention
# Scoped to this script's own artefacts so unrelated files under backups/
# (e.g. pre-restore safety copies) are never touched.
log "Cleaning up local backups older than $RETENTION_DAYS days..."
find "$BACKUP_DIR" -maxdepth 1 -type d -name 'influx_*' -mtime +"$RETENTION_DAYS" \
    -exec rm -rf {} + 2>/dev/null
find "$BACKUP_DIR" -maxdepth 1 -type f \( -name 'export_*.csv' -o -name 'system_*.tar.gz' \) \
    -mtime +"$RETENTION_DAYS" -delete 2>/dev/null

# ------------------------------------------------------- 4. off-device copy
OFFSITE="not configured"
if [ -n "${RESTIC_REPOSITORY:-}" ]; then
    command -v restic >/dev/null 2>&1 \
        || fail "RESTIC_REPOSITORY is set but restic is not installed (sudo apt-get install restic)"
    [ -n "${RESTIC_PASSWORD_FILE:-}" ] && [ -r "$RESTIC_PASSWORD_FILE" ] \
        || fail "RESTIC_REPOSITORY is set but RESTIC_PASSWORD_FILE is missing or unreadable"

    # A repository URL can carry a login (rest:https://user:password@host/).
    # Messages and alerts show it without that part.
    REPO_LABEL=$(sed -E 's#//[^/@]*@#//#' <<< "$RESTIC_REPOSITORY")

    log "Copying to the off-device repository..."
    # First run: create the repository. "cat config" is restic's own test for
    # whether one exists.
    #
    # Every restic call has a time limit. Recent versions keep retrying an
    # unreachable server for a long time, and the failure alert below must go
    # out before systemd's TimeoutStartSec (3600 s) kills the unit silently.
    if ! timeout "$RESTIC_PROBE_TIMEOUT" restic cat config >/dev/null 2>&1; then
        timeout "$RESTIC_PROBE_TIMEOUT" restic init >/dev/null 2>&1 \
            || fail "Off-device repository is unreachable or could not be created ($REPO_LABEL)"
        log "  created a new restic repository"
    fi
    timeout "$RESTIC_BACKUP_TIMEOUT" restic backup --quiet --tag soil-sensor "$TARGET" "$ARCHIVE" 2>&1 \
        || fail "Off-device copy failed or timed out (restic backup to $REPO_LABEL). The local backup $TARGET is intact."
    # Thinning is best effort: a failure here leaves extra snapshots, not a
    # missing backup.
    timeout 600 restic forget --quiet --tag soil-sensor --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune \
        >/dev/null 2>&1 || log "⚠ restic forget/prune failed (non-fatal)"
    OFFSITE="$REPO_LABEL"
    log "✓ Off-device copy complete"
else
    log "⚠ No off-device copy: RESTIC_REPOSITORY is not set. This backup is on the same drive as the data."
    # One nudge a week, not one a night.
    alert warning "Soil sensor backup is not copied off the Pi" \
        "Last night's backup succeeded, but it is on the same USB drive as the data, so losing the drive loses both.\\nSet RESTIC_REPOSITORY and RESTIC_PASSWORD_FILE in $CONFIG_DIR/backup.env (see rpi-setup/RECOVERY.md)." \
        --topic backup-no-offsite --rate-limit-seconds 604800 || true
fi

# ---------------------------------------------------------- 5. restore check
VERIFIED="skipped"
run_verify=false
case "$BACKUP_VERIFY" in
    always) run_verify=true ;;
    weekly) [ "$(date +%u)" = "7" ] && run_verify=true ;;
    never)  ;;
    *)      log "⚠ BACKUP_VERIFY='$BACKUP_VERIFY' is not weekly, always or never: skipping the restore check" ;;
esac
if [ "$run_verify" = "true" ]; then
    [ -n "$RESTORE_SCRIPT" ] || fail "Restore check wanted but restore-influxdb.sh was not found"
    log "Restoring the new backup into a scratch bucket to prove it restores..."
    if VERIFY_OUT=$(INFLUX_HOST="$INFLUX_HOST" INFLUX_ORG="$INFLUX_ORG" INFLUX_BUCKET="$INFLUX_BUCKET" \
            "$RESTORE_SCRIPT" --verify "$TARGET" 2>&1); then
        VERIFIED=$(grep -m1 '^✓ Restore check' <<< "$VERIFY_OUT" || echo "passed")
        log "$VERIFIED"
    else
        printf '%s\n' "$VERIFY_OUT"
        fail "Backup $TARGET was written but did NOT restore: $(printf '%s\n' "$VERIFY_OUT" | tail -1)"
    fi
fi

# --------------------------------------------------------------- 6. heartbeat
if [ -n "${BACKUP_HEARTBEAT_URL:-}" ]; then
    if curl -fsS --max-time 10 --retry 2 "$BACKUP_HEARTBEAT_URL" > /dev/null 2>&1; then
        log "✓ Heartbeat sent"
    else
        log "⚠ Heartbeat ping failed (the backup itself succeeded)"
    fi
fi

BACKUP_COUNT=$(find "$BACKUP_DIR" -maxdepth 1 -type d -name "influx_*" | wc -l)
TOTAL_SIZE=$(du -sh "$BACKUP_DIR" | awk '{print $1}')
log "Backup Summary:"
log "  Local backups:   $BACKUP_COUNT ($TOTAL_SIZE)"
log "  Off-device copy: $OFFSITE"
log "  Restore check:   $VERIFIED"
log "═══════════════════════════════════════"
log "Backup Complete"
log "═══════════════════════════════════════"
