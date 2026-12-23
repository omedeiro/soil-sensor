#!/bin/bash
# shellcheck disable=SC2016,SC2034  # conditions are eval-ed by expect(); OUT/RC are read there
#
# test-install-backup.sh
# Runs the real rpi-setup/install-backup.sh against scratch directories and a
# stub systemctl. Nothing outside a temp directory is touched and no sudo is
# needed.
#
# Usage: ./tests/test-install-backup.sh
# Exit codes: 0 all checks pass, 1 a check failed

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALLER="$REPO_ROOT/rpi-setup/install-backup.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/units" "$WORK/config" "$WORK/stub"

# systemctl stub: the timer is "enabled and active" once `enable` has been run.
cat > "$WORK/stub/systemctl" <<EOF
#!/bin/bash
echo "\$*" >> "$WORK/systemctl.log"
case "\$1" in
    is-enabled) [ -f "$WORK/enabled" ] && echo enabled || { echo disabled; exit 1; } ;;
    is-active)  [ -f "$WORK/enabled" ] && echo active  || { echo inactive; exit 3; } ;;
    enable)     touch "$WORK/enabled" ;;
esac
EOF
# Stand-ins so the result does not depend on what this machine has installed.
printf '#!/bin/bash\nexit 0\n' > "$WORK/stub/influx"
printf '#!/bin/bash\nexit 0\n' > "$WORK/stub/restic"
chmod +x "$WORK/stub/"*

PASSED=0
FAILED=0
ok()  { PASSED=$((PASSED + 1)); }
bad() { FAILED=$((FAILED + 1)); echo "✗ $1"; printf '%s\n' "${OUT:-}" | tail -12 | sed 's/^/      /'; }
expect() { if eval "$2"; then ok; else bad "$1"; fi; }   # expect NAME CONDITION

run() {         # run [ARGS...] -> runs the installer, sets OUT and RC
    OUT=$(PATH="$WORK/stub:$PATH" BIN_DIR="$WORK/bin" UNIT_DEST="$WORK/units" \
        CONFIG_DIR="$WORK/config" LOG_DIR="$WORK/logs" "$INSTALLER" "$@" 2>&1)
    RC=$?
}

echo "install-backup: audit before anything is installed"
run --check
expect "--check exits 1" '[ "$RC" -eq 1 ]'
expect "names the missing script" 'grep -q "sensor-backup.sh is not installed" <<< "$OUT"'
expect "names the timer" 'grep -q "sensor-backup.timer is disabled/inactive" <<< "$OUT"'
expect "--check changes nothing" '[ -z "$(find "$WORK/bin" "$WORK/units" "$WORK/config" -type f)" ] && ! grep -q "^enable" "$WORK/systemctl.log"'

echo "install-backup: install"
run
expect "exits 0" '[ "$RC" -eq 0 ]'
expect "installs the backup script, executable" '[ -x "$WORK/bin/sensor-backup.sh" ]'
expect "installs the restore script, executable" '[ -x "$WORK/bin/restore-influxdb.sh" ]'
expect "installs both units" '[ -f "$WORK/units/sensor-backup.service" ] && [ -f "$WORK/units/sensor-backup.timer" ]'
expect "the unit runs the installed copy" 'grep -q "^ExecStart=/usr/local/bin/sensor-backup.sh" "$WORK/units/sensor-backup.service"'
expect "enables and starts the timer" 'grep -q "^enable --now sensor-backup.timer" "$WORK/systemctl.log"'
expect "reloads systemd first" 'grep -n "" "$WORK/systemctl.log" | grep -A1 "daemon-reload" | grep -q "enable --now"'
expect "creates backup.env, owner only" '[ "$(stat -c %a "$WORK/config/backup.env")" = "600" ]'
expect "backup.env sets nothing by default" '! grep -q "^[A-Z_]*=" "$WORK/config/backup.env"'
expect "warns that backups stay on the same drive" 'grep -q "RESTIC_REPOSITORY is not set" <<< "$OUT"'
expect "warns that no heartbeat is set" 'grep -q "BACKUP_HEARTBEAT_URL is not set" <<< "$OUT"'
run --check
expect "--check now exits 0" '[ "$RC" -eq 0 ]'

echo "install-backup: settings are kept and checked"
cat >> "$WORK/config/backup.env" <<EOF
RESTIC_REPOSITORY=/somewhere/else
BACKUP_HEARTBEAT_URL=https://example.invalid/ping
EOF
run
expect "a second install keeps backup.env" 'grep -q "^RESTIC_REPOSITORY=/somewhere/else" "$WORK/config/backup.env"'
expect "a repository with no password file is an error" '[ "$RC" -eq 1 ] && grep -q "RESTIC_PASSWORD_FILE is not" <<< "$OUT"'
echo "RESTIC_PASSWORD_FILE=$WORK/config/restic-password" >> "$WORK/config/backup.env"
run --check
expect "a password file that does not exist is an error" '[ "$RC" -eq 1 ] && grep -q "does not exist" <<< "$OUT"'
echo "scratch" > "$WORK/config/restic-password"
run --check
expect "complete settings pass" '[ "$RC" -eq 0 ] && grep -q "off-device copy configured" <<< "$OUT" && grep -q "BACKUP_HEARTBEAT_URL set" <<< "$OUT"'
expect "the heartbeat URL is never printed" '! grep -q "example.invalid" <<< "$OUT"'

echo "install-backup: drift"
echo "# edited on the Pi" >> "$WORK/bin/sensor-backup.sh"
run --check
expect "an installed copy that differs from the checkout is reported" '[ "$RC" -eq 1 ] && grep -q "sensor-backup.sh differs" <<< "$OUT"'
run
run --check
expect "installing again refreshes it" '[ "$RC" -eq 0 ]'

echo "install-backup: usage"
run --nonsense
expect "an unknown argument is an error" '[ "$RC" -eq 1 ] && grep -q "Unknown argument" <<< "$OUT"'

echo ""
echo "install-backup: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
