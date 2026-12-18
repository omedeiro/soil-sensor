#!/bin/bash
#
# restore-influxdb.sh
# Restore InfluxDB from a backup written by sensor-backup.sh, or prove that a
# backup can be restored without touching the live data.
#
# Everything goes through `influx restore` against the running database. No
# data directory is moved or copied by hand: the script this replaces moved
# the live data aside first and then failed, because the backup is not a copy
# of the data directory.
#
# Usage:
#   ./restore-influxdb.sh --list
#   ./restore-influxdb.sh --verify [BACKUP_DIR]      # safe, changes nothing that lasts
#   ./restore-influxdb.sh --bucket [BACKUP_DIR]      # put the readings back
#   ./restore-influxdb.sh --full   [BACKUP_DIR]      # rebuild an empty InfluxDB
#
#   BACKUP_DIR defaults to the newest influx_* directory under
#   /mnt/sensor-data/backups. Add --yes to skip the confirmation prompt.
#
# Modes:
#   --verify   Restores the sensor-readings bucket from the backup into a new
#              scratch bucket, counts what arrived, deletes the scratch bucket.
#              sensor-backup.sh runs this every Sunday on the backup it just made.
#
#   --bucket   For "readings were deleted or damaged but InfluxDB works".
#              Restores the backup into a scratch bucket and copies its
#              readings into sensor-readings, 30 days at a time. The bucket
#              keeps its ID, so the sensors' write token and Grafana's read
#              token keep working. Readings newer than the backup are kept.
#              (If the bucket no longer exists at all it is recreated from
#              the backup with a new ID, and scoped tokens must be replaced.)
#
#   --full     For "the drive was replaced and InfluxDB is brand new". Replaces
#              EVERYTHING in the target, including users and tokens, with the
#              contents of the backup, so the sensors' and Grafana's tokens
#              work again without being touched. The token used to run it
#              stops working the moment it finishes.
#
# Token: $INFLUX_ADMIN_TOKEN, else INFLUX_ADMIN_TOKEN= in
# /mnt/sensor-data/config/backup.env, else INFLUX_TOKEN= in panel-health.env.
# It must be an operator (all-access) token for the InfluxDB being restored into.
#
# Exit codes: 0 done, 1 failed, 2 bad usage

set -uo pipefail

BACKUP_ROOT="${BACKUP_DIR:-/mnt/sensor-data/backups}"
CONFIG_DIR="${CONFIG_DIR:-/mnt/sensor-data/config}"
INFLUX_ORG="${INFLUX_ORG:-soil-monitoring}"
INFLUX_BUCKET="${INFLUX_BUCKET:-sensor-readings}"
INFLUX_HOST="${INFLUX_HOST:-http://localhost:8086}"

MODE=""
SOURCE=""
ASSUME_YES=false

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }
die()   { echo "✗ $1" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --list|--verify|--bucket|--full)
            [ -z "$MODE" ] || { echo "Choose one of --list, --verify, --bucket, --full" >&2; exit 2; }
            MODE=${1#--} ;;
        --yes)     ASSUME_YES=true ;;
        -h|--help) usage; exit 0 ;;
        -*)        echo "Unknown option: $1" >&2; exit 2 ;;
        *)         [ -z "$SOURCE" ] || { echo "Only one backup directory can be given" >&2; exit 2; }
                   SOURCE=$1 ;;
    esac
    shift
done
[ -n "$MODE" ] || { usage >&2; exit 2; }

read_var() {  # read_var <file> <key>
    [ -r "$1" ] || return 1
    grep -m1 "^$2=" "$1" 2>/dev/null | cut -d= -f2- | tr -d '"'"'"''
}

newest_backup() {
    find "$BACKUP_ROOT" -maxdepth 1 -type d -name 'influx_*' 2>/dev/null | sort | tail -1
}

# ── --list ───────────────────────────────────────────────────────────────────
if [ "$MODE" = "list" ]; then
    found=0
    while IFS= read -r dir; do
        [ -n "$dir" ] || continue
        found=$((found + 1))
        state="ok"
        ls "$dir"/*.manifest >/dev/null 2>&1 || state="NO MANIFEST (unusable)"
        printf '%s  %6s  %s\n' "$(basename "$dir")" "$(du -sh "$dir" | cut -f1)" "$state"
    done < <(find "$BACKUP_ROOT" -maxdepth 1 -type d -name 'influx_*' 2>/dev/null | sort)
    [ "$found" -gt 0 ] || die "No influx_* backups in $BACKUP_ROOT"
    exit 0
fi

# ── Preconditions shared by the restoring modes ──────────────────────────────
command -v influx >/dev/null 2>&1 \
    || die "influx CLI not installed on the host. Install it with rpi-setup/install-influx-cli.sh"
command -v jq >/dev/null 2>&1 || die "'jq' not found (sudo apt-get install jq)"

[ -n "$SOURCE" ] || SOURCE=$(newest_backup)
[ -n "$SOURCE" ] || die "No influx_* backups in $BACKUP_ROOT"
[ -d "$SOURCE" ] || die "Not a directory: $SOURCE"
ls "$SOURCE"/*.manifest >/dev/null 2>&1 \
    || die "$SOURCE has no manifest: it is not a complete influx backup"

INFLUX_TOKEN="${INFLUX_ADMIN_TOKEN:-${INFLUX_TOKEN:-}}"
[ -n "$INFLUX_TOKEN" ] || INFLUX_TOKEN="$(read_var "$CONFIG_DIR/backup.env" INFLUX_ADMIN_TOKEN)"
[ -n "$INFLUX_TOKEN" ] || INFLUX_TOKEN="$(read_var "$CONFIG_DIR/panel-health.env" INFLUX_TOKEN)"
[ -n "$INFLUX_TOKEN" ] || die "No InfluxDB token found (checked \$INFLUX_ADMIN_TOKEN, backup.env, panel-health.env)"
export INFLUX_TOKEN INFLUX_HOST INFLUX_ORG

curl -fsS -m 10 "$INFLUX_HOST/health" >/dev/null 2>&1 \
    || die "InfluxDB is not responding at $INFLUX_HOST. Start it first (docker compose up -d); a restore goes through the running database."

confirm() {     # confirm PROMPT
    [ "$ASSUME_YES" = "true" ] && return 0
    local answer
    read -r -p "$1 Type yes to continue: " answer
    [ "$answer" = "yes" ]
}

# count_points BUCKET -> number of sensor readings stored in it (all time)
# Counts the _measurement column, not _value: a bucket holds integer and float
# fields, and count() refuses a column of mixed type.
count_points() {
    influx query --raw \
        "from(bucket: \"$1\")
           |> range(start: 0)
           |> filter(fn: (r) => r._measurement == \"sensor_reading\" or r._measurement == \"climate_reading\")
           |> keep(columns: [\"_measurement\"])
           |> group()
           |> count(column: \"_measurement\")" 2>/dev/null \
        | awk -F, '!/^#/ && NF > 1 && $NF ~ /^[0-9]+\r?$/ { gsub(/\r/, "", $NF); total += $NF } END { print total + 0 }'
}

bucket_id() {   # bucket_id NAME -> its ID, or nothing
    influx bucket list --name "$1" --json 2>/dev/null | jq -r '.[0].id // empty' 2>/dev/null
}

echo "Backup:   $SOURCE ($(du -sh "$SOURCE" | cut -f1))"
echo "Database: $INFLUX_HOST (org $INFLUX_ORG)"
echo ""

# ── --verify ─────────────────────────────────────────────────────────────────
if [ "$MODE" = "verify" ]; then
    SCRATCH="restore-check-$(date +%Y%m%d%H%M%S)-$$"
    cleanup() {
        local id
        id=$(bucket_id "$SCRATCH")
        [ -n "$id" ] && influx bucket delete --id "$id" >/dev/null 2>&1
    }
    trap cleanup EXIT

    echo "Restoring '$INFLUX_BUCKET' from the backup into scratch bucket '$SCRATCH'..."
    influx restore "$SOURCE" --bucket "$INFLUX_BUCKET" --new-bucket "$SCRATCH" 2>&1 \
        || die "influx restore failed: this backup does not restore"

    points=$(count_points "$SCRATCH")
    [ "$points" -gt 0 ] 2>/dev/null \
        || die "The backup restored but contains no sensor readings (counted: ${points:-none})"

    echo "✓ Restore check passed: $points readings restored from $(basename "$SOURCE")"
    exit 0
fi

# ── --bucket ─────────────────────────────────────────────────────────────────
if [ "$MODE" = "bucket" ]; then
    existing=$(bucket_id "$INFLUX_BUCKET")

    # The bucket is gone altogether: restore it directly. It gets a new ID, so
    # tokens that were scoped to the old one cannot be saved.
    if [ -z "$existing" ]; then
        echo "'$INFLUX_BUCKET' does not exist; it will be created from the backup."
        confirm "Restore '$INFLUX_BUCKET' from $(basename "$SOURCE")?" || { echo "Aborted."; exit 1; }
        influx restore "$SOURCE" --bucket "$INFLUX_BUCKET" 2>&1 || die "influx restore failed"
        echo ""
        echo "✓ Restored '$INFLUX_BUCKET' ($(count_points "$INFLUX_BUCKET") readings, bucket ID $(bucket_id "$INFLUX_BUCKET"))"
        echo "  The bucket has a new ID. Tokens scoped to the old bucket (the sensors' write"
        echo "  token, Grafana's read token) are refused on it: create replacements in the"
        echo "  InfluxDB UI (Load Data, API Tokens) and update secrets.h, Grafana and the env"
        echo "  files. If you still have the whole backup, --full on a fresh InfluxDB avoids this."
        exit 0
    fi

    # The bucket exists: copy the backup's readings INTO it. Its ID does not
    # change, so every token keeps working and no sensor needs reflashing.
    before=$(count_points "$INFLUX_BUCKET")
    echo "'$INFLUX_BUCKET' has $before readings now."
    echo "The readings in the backup will be written into it. Readings already there are"
    echo "kept; where both have the same sensor and timestamp, the backup's value wins."
    confirm "Copy the readings from $(basename "$SOURCE") into '$INFLUX_BUCKET'?" || { echo "Aborted."; exit 1; }

    SCRATCH="restore-merge-$(date +%Y%m%d%H%M%S)-$$"
    cleanup() {
        local id
        id=$(bucket_id "$SCRATCH")
        [ -n "$id" ] && influx bucket delete --id "$id" >/dev/null 2>&1
    }
    trap cleanup EXIT

    influx restore "$SOURCE" --bucket "$INFLUX_BUCKET" --new-bucket "$SCRATCH" 2>&1 \
        || die "influx restore failed; '$INFLUX_BUCKET' was not touched"
    in_backup=$(count_points "$SCRATCH")
    [ "$in_backup" -gt 0 ] 2>/dev/null || die "The backup contains no sensor readings; '$INFLUX_BUCKET' was not touched"

    # 30 days per query keeps each copy small enough for the Pi's memory.
    days="${RESTORE_DAYS:-400}"
    echo "Copying $in_backup readings (last $days days, 30 days at a time)..."
    k=0
    while [ $((k * 30)) -lt "$days" ]; do
        stop="-$((k * 30))d"
        [ "$k" -eq 0 ] && stop="now()"
        # The tail reduces the reply to one number. It counts _measurement, not
        # _value: one bucket holds both integer and float fields, and count()
        # refuses a column of mixed type.
        if ! copy_err=$(influx query --raw \
            "from(bucket: \"$SCRATCH\")
               |> range(start: -$(((k + 1) * 30))d, stop: $stop)
               |> to(bucket: \"$INFLUX_BUCKET\", org: \"$INFLUX_ORG\")
               |> keep(columns: [\"_measurement\"]) |> group() |> count(column: \"_measurement\")" 2>&1 >/dev/null); then
            echo "$copy_err" >&2
            die "Copy failed in the window ending $stop. '$INFLUX_BUCKET' holds what was copied so far; run again to finish (copying twice is harmless)."
        fi
        k=$((k + 1))
    done

    echo ""
    echo "✓ '$INFLUX_BUCKET' now has $(count_points "$INFLUX_BUCKET") readings (was $before; the backup held $in_backup)."
    echo "  Bucket ID and tokens are unchanged."
    exit 0
fi

# ── --full ───────────────────────────────────────────────────────────────────
echo "FULL RESTORE replaces every bucket, user and token in $INFLUX_HOST"
echo "with the contents of the backup. Anything written since $(basename "$SOURCE") is lost."
echo "Use this on a freshly set up InfluxDB after replacing the drive."
echo "If InfluxDB still works and only the readings are wrong, use --bucket instead."
confirm "Replace everything in this InfluxDB?" || { echo "Aborted."; exit 1; }

# A full restore refuses to run when an org is named, even through the
# environment.
env -u INFLUX_ORG influx restore "$SOURCE" --full 2>&1 || die "influx restore --full failed"

echo ""
echo "✓ Full restore complete from $(basename "$SOURCE")."
echo "  Users and tokens are now the ones in the backup: the token used for this"
echo "  command no longer works, and the sensors' and Grafana's tokens work again."
echo "  Check: curl -s $INFLUX_HOST/health, then the Grafana dashboards."
exit 0
