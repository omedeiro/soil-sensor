#!/bin/bash
# shellcheck disable=SC2016,SC2034  # conditions are eval-ed by expect(); OUT/RC are read there
#
# test-backup-restore.sh
# Backs up and restores a REAL InfluxDB, started for this test in a scratch
# directory on a spare port and thrown away afterwards. It never connects to
# an InfluxDB that was already running.
#
# A backup that has not been restored is a guess. This runs
# rpi-setup/scripts/sensor-backup.sh and restore-influxdb.sh through the cases
# that matter: a normal night, a night where it must fail loudly, a rehearsal
# restore, putting deleted readings back, and rebuilding an empty database
# after the drive is replaced.
#
# Needs `influxd` and `influx` (2.x) on PATH. CI lifts both out of the InfluxDB
# image that docker-compose.yml pins. `restic` is optional: without it the
# off-device cases are skipped and say so (REQUIRE_RESTIC=1, as in CI, makes
# that a failure instead).
#
# Usage: ./tests/test-backup-restore.sh
# Exit codes: 0 all checks pass, 1 a check failed, 77 influxd/influx not found

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKUP="$REPO_ROOT/rpi-setup/scripts/sensor-backup.sh"
RESTORE="$REPO_ROOT/rpi-setup/scripts/restore-influxdb.sh"

for tool in influxd influx jq curl; do
    command -v "$tool" >/dev/null 2>&1 || { echo "SKIP: '$tool' not on PATH"; exit 77; }
done

WORK=$(mktemp -d)
INFLUXD_PID=""
stop_influxd() {
    [ -n "$INFLUXD_PID" ] && kill "$INFLUXD_PID" 2>/dev/null && wait "$INFLUXD_PID" 2>/dev/null
    INFLUXD_PID=""
}
trap 'stop_influxd; rm -rf "$WORK"' EXIT

PASSED=0
FAILED=0
ok()  { PASSED=$((PASSED + 1)); }
bad() { FAILED=$((FAILED + 1)); echo "✗ $1"; [ -n "${OUT:-}" ] && printf '%s\n' "$OUT" | tail -8 | sed 's/^/      /'; }
expect() { if eval "$2"; then ok; else bad "$1"; fi; }   # expect NAME CONDITION

PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
HOST="http://127.0.0.1:$PORT"
ORG="soil-monitoring"
BUCKET="sensor-readings"

# start_influxd TOKEN: a brand new, empty InfluxDB with TOKEN as its operator token
start_influxd() {
    rm -rf "$WORK/db"
    mkdir -p "$WORK/db"
    influxd --bolt-path "$WORK/db/influxd.bolt" --sqlite-path "$WORK/db/influxd.sqlite" \
            --engine-path "$WORK/db/engine" --http-bind-address "127.0.0.1:$PORT" \
            --reporting-disabled > "$WORK/influxd.log" 2>&1 &
    INFLUXD_PID=$!
    for _ in $(seq 1 60); do
        curl -fsS -m 2 "$HOST/health" >/dev/null 2>&1 && break
        sleep 0.5
    done
    influx setup --host "$HOST" --username admin --password "$(head -c 18 /dev/urandom | base64)" \
        --org "$ORG" --bucket "$BUCKET" --retention 365d --token "$1" --force \
        --configs-path "$WORK/influx-configs-$1" >/dev/null 2>&1 \
        || { echo "FATAL: could not set up the scratch InfluxDB"; tail -5 "$WORK/influxd.log"; exit 1; }
}

api_status() {  # api_status TOKEN -> HTTP status of an authenticated read
    curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Token $1" "$HOST/api/v2/buckets"
}

write_status() {    # write_status TOKEN -> HTTP status of one sensor write
    curl -s -o /dev/null -w '%{http_code}' -XPOST \
        "$HOST/api/v2/write?org=$ORG&bucket=$BUCKET&precision=s" \
        -H "Authorization: Token $1" -d "sensor_reading,device_id=sensor-1 moisture=51.5"
}

count_readings() {  # count_readings TOKEN [MEASUREMENT] -> rows stored
    local filter='r._measurement == "sensor_reading" or r._measurement == "climate_reading"'
    [ -n "${2:-}" ] && filter="r._measurement == \"$2\""
    influx query --host "$HOST" --org "$ORG" --token "$1" --raw \
        "from(bucket: \"$BUCKET\") |> range(start: 0) |> filter(fn: (r) => $filter)
           |> keep(columns: [\"_measurement\"]) |> group() |> count(column: \"_measurement\")" 2>/dev/null \
        | awk -F, '!/^#/ && NF > 1 && $NF ~ /^[0-9]+\r?$/ { gsub(/\r/, "", $NF); n += $NF } END { print n + 0 }'
}

scratch_buckets() { # buckets a restore left behind
    influx bucket list --host "$HOST" --org "$ORG" --token "$1" --json 2>/dev/null \
        | jq -r '.[].name' | grep -c '^restore-' || true
}

# ── A database with a day of readings from nine sensors ──────────────────────
TOKEN_A="operator-token-original"
start_influxd "$TOKEN_A"

NOW=$(date +%s)
{
    for sensor in 1 2 3 4 5 6 7; do
        for k in $(seq 0 47); do
            # one float field and one integer field, like the firmware writes
            echo "sensor_reading,device_id=sensor-$sensor,location=room moisture=$((40 + sensor)).5,raw_adc=$((500 + k))i $((NOW - k * 1800))"
        done
    done
    for sensor in 8 9; do
        for k in $(seq 0 47); do
            echo "climate_reading,device_id=sensor-$sensor,location=room humidity=45.5,temperature_c=21.5 $((NOW - k * 1800))"
        done
    done
} > "$WORK/points.lp"
curl -fsS -XPOST "$HOST/api/v2/write?org=$ORG&bucket=$BUCKET&precision=s" \
    -H "Authorization: Token $TOKEN_A" --data-binary @"$WORK/points.lp" \
    || { echo "FATAL: could not write the sample readings"; exit 1; }
TOTAL=$(count_readings "$TOKEN_A")
SOIL=$(count_readings "$TOKEN_A" sensor_reading)
expect "sample data is in place" '[ "$TOTAL" -eq 864 ] && [ "$SOIL" -eq 672 ]'

# A token scoped to the bucket, like the one flashed into every sensor.
BUCKET_ID=$(influx bucket list --host "$HOST" --org "$ORG" --token "$TOKEN_A" --name "$BUCKET" --json | jq -r '.[0].id')
SENSOR_TOKEN=$(influx auth create --host "$HOST" --org "$ORG" --token "$TOKEN_A" \
    --write-bucket "$BUCKET_ID" --description "sensor write token" --json | jq -r '.token')
expect "the sensors' token can write" '[ "$(write_status "$SENSOR_TOKEN")" = "204" ]'
TOTAL=$(count_readings "$TOKEN_A")      # one more reading now

# ── The Pi's files, in miniature ─────────────────────────────────────────────
mkdir -p "$WORK/config" "$WORK/grafana" "$WORK/etc/cloudflared"
echo "grafana database stand-in" > "$WORK/grafana/grafana.db"
echo "WEBHOOK=stand-in" > "$WORK/config/slack_webhook_url"
echo '{"tunnel":"stand-in"}' > "$WORK/etc/cloudflared/credentials.json"
cat > "$WORK/alert.sh" <<EOF
#!/bin/bash
echo "\$* [state: \${RATE_LIMIT_DIR:-shared}]" >> "$WORK/alerts.log"
EOF
chmod +x "$WORK/alert.sh"
: > "$WORK/alerts.log"

backup() {      # backup [VAR=value ...] -> runs sensor-backup.sh, sets OUT and RC
    OUT=$(env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD_FILE -u BACKUP_HEARTBEAT_URL \
        BACKUP_DIR="$WORK/backups" CONFIG_DIR="$WORK/config" GRAFANA_DATA_DIR="$WORK/grafana" \
        BACKUP_EXTRA_PATHS="$WORK/etc/cloudflared $WORK/etc/not-there" \
        INFLUX_HOST="$HOST" INFLUX_ORG="$ORG" INFLUX_BUCKET="$BUCKET" \
        INFLUX_ADMIN_TOKEN="$TOKEN_A" SLACK_SCRIPT="$WORK/alert.sh" BACKUP_VERIFY=never \
        "$@" "$BACKUP" 2>&1)
    RC=$?
}

restore() {     # restore TOKEN ARGS... -> runs restore-influxdb.sh, sets OUT and RC
    local token=$1
    shift
    OUT=$(env -u INFLUX_TOKEN BACKUP_DIR="$WORK/backups" CONFIG_DIR="$WORK/config" \
        INFLUX_HOST="$HOST" INFLUX_ORG="$ORG" INFLUX_BUCKET="$BUCKET" \
        INFLUX_ADMIN_TOKEN="$token" "$RESTORE" "$@" 2>&1)
    RC=$?
}

# ── A normal night ───────────────────────────────────────────────────────────
echo "backup: a normal night"
backup BACKUP_VERIFY=always BACKUP_HEARTBEAT_URL="$HOST/health"
LATEST=$(find "$WORK/backups" -maxdepth 1 -type d -name 'influx_*' | sort | tail -1)
ARCHIVE=$(find "$WORK/backups" -maxdepth 1 -name 'system_*.tar.gz' | sort | tail -1)
expect "exits 0" '[ "$RC" -eq 0 ]'
expect "writes an InfluxDB backup with a manifest" '[ -n "$LATEST" ] && ls "$LATEST"/*.manifest >/dev/null 2>&1'
expect "archives the Grafana database" 'tar -tzf "$ARCHIVE" | grep -q "grafana/grafana.db"'
expect "archives the config directory" 'tar -tzf "$ARCHIVE" | grep -q "config/slack_webhook_url"'
expect "archives the tunnel credentials" 'tar -tzf "$ARCHIVE" | grep -q "cloudflared/credentials.json"'
expect "the archive is readable by its owner only" '[ "$(stat -c %a "$ARCHIVE")" = "600" ]'
expect "the backup directory is owner only" '[ "$(stat -c %a "$WORK/backups")" = "700" ]'
expect "exports a CSV" 'ls "$WORK/backups"/export_*.csv >/dev/null 2>&1'
expect "restores the new backup as a check" 'grep -q "Restore check passed: $TOTAL readings" <<< "$OUT"'
expect "the check leaves no scratch bucket" '[ "$(scratch_buckets "$TOKEN_A")" -eq 0 ]'
expect "pings the heartbeat" 'grep -q "Heartbeat sent" <<< "$OUT"'
expect "says the copy is on the same drive" 'grep -q "No off-device copy" <<< "$OUT"'
expect "and sends the weekly nudge about it" 'grep -q "topic backup-no-offsite --rate-limit-seconds 604800" "$WORK/alerts.log"'
expect "keeps its alert state out of the shared directory" 'grep -q "backup-no-offsite.*state: $WORK/backups/.alert-state" "$WORK/alerts.log"'
expect "does not report a failure" '! grep -q "FAILED" "$WORK/alerts.log"'

backup BACKUP_HEARTBEAT_URL="http://127.0.0.1:1/unreachable"
expect "an unreachable heartbeat does not fail the backup" '[ "$RC" -eq 0 ] && grep -q "Heartbeat ping failed" <<< "$OUT"'

# ── Local retention ──────────────────────────────────────────────────────────
mkdir -p "$WORK/backups/influx_20200101_000000" "$WORK/backups/pre-restore-keep"
touch "$WORK/backups/system_20200101_000000.tar.gz"
touch -d '40 days ago' "$WORK/backups/influx_20200101_000000" "$WORK/backups/system_20200101_000000.tar.gz" \
    "$WORK/backups/pre-restore-keep"
backup
expect "old backups are pruned" '[ ! -e "$WORK/backups/influx_20200101_000000" ] && [ ! -e "$WORK/backups/system_20200101_000000.tar.gz" ]'
expect "files it did not write are left alone" '[ -d "$WORK/backups/pre-restore-keep" ]'

# ── Nights that must fail loudly ─────────────────────────────────────────────
echo "backup: failures are loud"
: > "$WORK/alerts.log"
backup INFLUX_HOST="http://127.0.0.1:1"
expect "database down: exits 1" '[ "$RC" -eq 1 ]'
expect "database down: alerts" 'grep -q "FAILED.*not responding" "$WORK/alerts.log"'
expect "database down: no heartbeat" '! grep -q "Heartbeat sent" <<< "$OUT"'

: > "$WORK/alerts.log"
backup INFLUX_ADMIN_TOKEN="not-a-valid-token" BACKUP_HEARTBEAT_URL="$HOST/health"
expect "rejected token: exits 1" '[ "$RC" -eq 1 ]'
expect "rejected token: alerts" 'grep -q "FAILED.*influx backup failed" "$WORK/alerts.log"'
expect "rejected token: no heartbeat" '! grep -q "Heartbeat sent" <<< "$OUT"'

# ── Off-device copy ──────────────────────────────────────────────────────────
if command -v restic >/dev/null 2>&1; then
    echo "backup: off-device copy (restic)"
    echo "scratch-repository-password" > "$WORK/restic.pass"
    : > "$WORK/alerts.log"
    backup RESTIC_REPOSITORY="$WORK/offsite" RESTIC_PASSWORD_FILE="$WORK/restic.pass"
    expect "exits 0" '[ "$RC" -eq 0 ]'
    expect "creates the repository on first use" 'grep -q "created a new restic repository" <<< "$OUT"'
    SNAPSHOTS=$(RESTIC_REPOSITORY="$WORK/offsite" RESTIC_PASSWORD_FILE="$WORK/restic.pass" restic snapshots --json 2>/dev/null | jq length)
    expect "stores one snapshot" '[ "$SNAPSHOTS" = "1" ]'
    expect "does not nudge about a missing off-device copy" '! grep -q "backup-no-offsite" "$WORK/alerts.log"'
    rm -rf "$WORK/out"
    RESTIC_REPOSITORY="$WORK/offsite" RESTIC_PASSWORD_FILE="$WORK/restic.pass" \
        restic restore latest --target "$WORK/out" >/dev/null 2>&1
    expect "the snapshot holds the InfluxDB backup and the archive" \
        '[ -n "$(find "$WORK/out" -name "*.manifest")" ] && [ -n "$(find "$WORK/out" -name "system_*.tar.gz")" ]'

    backup RESTIC_REPOSITORY="$WORK/offsite" RESTIC_PASSWORD_FILE="$WORK/restic.pass"
    SNAPSHOTS=$(RESTIC_REPOSITORY="$WORK/offsite" RESTIC_PASSWORD_FILE="$WORK/restic.pass" restic snapshots --json 2>/dev/null | jq length)
    expect "a second night reuses the repository" '[ "$RC" -eq 0 ] && ! grep -q "created a new" <<< "$OUT"'

    : > "$WORK/alerts.log"
    backup RESTIC_REPOSITORY="$WORK/offsite" RESTIC_PASSWORD_FILE="$WORK/no-such-file"
    expect "missing password file: exits 1 and alerts" '[ "$RC" -eq 1 ] && grep -q "FAILED.*RESTIC_PASSWORD_FILE" "$WORK/alerts.log"'

    : > "$WORK/alerts.log"
    backup RESTIC_REPOSITORY="/proc/cannot-create-a-repository-here" RESTIC_PASSWORD_FILE="$WORK/restic.pass"
    expect "unreachable repository: exits 1 and alerts" '[ "$RC" -eq 1 ] && grep -q "FAILED.*repository" "$WORK/alerts.log"'

    # A stand-in restic that fails at once: how long the real one retries an
    # unreachable server depends on its version (up to 15 minutes), and this
    # case is about what the script prints, not about restic.
    mkdir -p "$WORK/failing-restic"
    printf '#!/bin/bash\nexit 1\n' > "$WORK/failing-restic/restic"
    chmod +x "$WORK/failing-restic/restic"
    : > "$WORK/alerts.log"
    backup PATH="$WORK/failing-restic:$PATH" \
        RESTIC_REPOSITORY="rest:http://someone:sample-login@127.0.0.1:1/repo" RESTIC_PASSWORD_FILE="$WORK/restic.pass"
    expect "a login in the repository URL stays out of the log and the alert" \
        '[ "$RC" -eq 1 ] && grep -q "127.0.0.1:1/repo" "$WORK/alerts.log" && ! grep -q "sample-login" "$WORK/alerts.log" && ! grep -q "sample-login" <<< "$OUT"'

    # Newer restic versions retry an unreachable server for minutes. The
    # script must give up and alert instead of waiting with them.
    printf '#!/bin/bash\nsleep 60\n' > "$WORK/failing-restic/restic"
    : > "$WORK/alerts.log"
    STARTED=$(date +%s)
    backup PATH="$WORK/failing-restic:$PATH" RESTIC_PROBE_TIMEOUT=1 \
        RESTIC_REPOSITORY="$WORK/offsite" RESTIC_PASSWORD_FILE="$WORK/restic.pass"
    expect "a restic that never answers: gives up, exits 1 and alerts" \
        '[ "$RC" -eq 1 ] && grep -q "FAILED.*repository" "$WORK/alerts.log" && [ $(($(date +%s) - STARTED)) -lt 30 ]'
elif [ -n "${REQUIRE_RESTIC:-}" ]; then
    bad "restic is not installed and REQUIRE_RESTIC is set"
else
    echo "backup: off-device copy SKIPPED (restic not installed)"
fi

# ── Restore: list and rehearse ───────────────────────────────────────────────
echo "restore: list and verify"
backup
LATEST=$(find "$WORK/backups" -maxdepth 1 -type d -name 'influx_*' | sort | tail -1)
restore "$TOKEN_A" --list
expect "--list shows the backups" '[ "$RC" -eq 0 ] && grep -q "$(basename "$LATEST").*ok" <<< "$OUT"'
restore "$TOKEN_A" --verify
expect "--verify passes on the newest backup" '[ "$RC" -eq 0 ] && grep -q "Restore check passed: $TOTAL readings" <<< "$OUT"'
expect "--verify changes nothing" '[ "$(count_readings "$TOKEN_A")" -eq "$TOTAL" ] && [ "$(scratch_buckets "$TOKEN_A")" -eq 0 ]'
mkdir -p "$WORK/backups/influx_broken"
restore "$TOKEN_A" --verify "$WORK/backups/influx_broken"
expect "--verify rejects a backup with no manifest" '[ "$RC" -eq 1 ] && grep -q "no manifest" <<< "$OUT"'
rmdir "$WORK/backups/influx_broken"
restore "$TOKEN_A"
expect "no mode is a usage error" '[ "$RC" -eq 2 ]'

# ── Restore: readings were deleted, the database is fine ─────────────────────
echo "restore: --bucket puts deleted readings back"
influx delete --host "$HOST" --org "$ORG" --token "$TOKEN_A" --bucket "$BUCKET" \
    --start 1970-01-01T00:00:00Z --stop 2100-01-01T00:00:00Z --predicate '_measurement="sensor_reading"'
expect "the soil readings are gone" '[ "$(count_readings "$TOKEN_A" sensor_reading)" -eq 0 ]'
# A reading that arrives after the backup must survive the restore.
curl -fsS -XPOST "$HOST/api/v2/write?org=$ORG&bucket=$BUCKET&precision=s" -H "Authorization: Token $TOKEN_A" \
    -d "climate_reading,device_id=sensor-8,location=room humidity=99.5 $(date +%s)"
restore "$TOKEN_A" --bucket --yes "$LATEST"
expect "exits 0" '[ "$RC" -eq 0 ]'
expect "the soil readings are back" '[ "$(count_readings "$TOKEN_A" sensor_reading)" -ge "$SOIL" ]'
expect "a reading newer than the backup is kept" '[ "$(count_readings "$TOKEN_A")" -eq $((TOTAL + 1)) ]'
expect "the bucket keeps its ID" '[ "$(influx bucket list --host "$HOST" --org "$ORG" --token "$TOKEN_A" --name "$BUCKET" --json | jq -r ".[0].id")" = "$BUCKET_ID" ]'
expect "the sensors' token still writes" '[ "$(write_status "$SENSOR_TOKEN")" = "204" ]'
expect "no scratch bucket is left" '[ "$(scratch_buckets "$TOKEN_A")" -eq 0 ]'

# ── Restore: the drive was replaced, InfluxDB is brand new ───────────────────
echo "restore: --full rebuilds an empty database"
stop_influxd
TOKEN_B="operator-token-of-the-new-install"
start_influxd "$TOKEN_B"
expect "the new database is empty" '[ "$(count_readings "$TOKEN_B")" -eq 0 ]'
expect "and does not know the old tokens" '[ "$(api_status "$TOKEN_A")" = "401" ]'
restore "$TOKEN_B" --full --yes "$LATEST"
expect "exits 0" '[ "$RC" -eq 0 ]'
expect "the original operator token works again" '[ "$(api_status "$TOKEN_A")" = "200" ]'
expect "the readings are back" '[ "$(count_readings "$TOKEN_A")" -eq "$TOTAL" ]'
expect "the sensors' token writes without being re-created" '[ "$(write_status "$SENSOR_TOKEN")" = "204" ]'
expect "the new install's setup token is gone, as the script says" '[ "$(api_status "$TOKEN_B")" = "401" ]'

restore "$TOKEN_A" --full "$LATEST" < /dev/null
expect "--full without --yes and without an answer does nothing" '[ "$RC" -eq 1 ] && grep -q "Aborted" <<< "$OUT"'

echo ""
echo "backup and restore: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
