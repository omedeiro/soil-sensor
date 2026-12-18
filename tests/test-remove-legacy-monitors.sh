#!/bin/bash
# shellcheck disable=SC2016,SC2034  # conditions are eval-ed by expect(); OUT/RC are read there
#
# test-remove-legacy-monitors.sh
# Runs rpi-setup/remove-legacy-monitors.sh against a scratch directory and a
# stub systemctl: report mode changes nothing, --apply removes exactly the
# retired units and leaves everything else in place.
#
# Usage: ./tests/test-remove-legacy-monitors.sh
# Exit codes: 0 all checks pass, 1 otherwise

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO_ROOT/rpi-setup/remove-legacy-monitors.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASSED=0
FAILED=0
ok()  { PASSED=$((PASSED + 1)); }
bad() { FAILED=$((FAILED + 1)); echo "✗ $1"; }
expect() { if eval "$2"; then ok; else bad "$1"; fi; }   # expect NAME CONDITION

mkdir -p "$WORK/bin"
cat > "$WORK/bin/systemctl" <<'STUB'
#!/bin/bash
echo "$*" >> "$SYSTEMCTL_LOG"
[ "$1" = "is-active" ] && echo active
exit 0
STUB
chmod +x "$WORK/bin/systemctl"

fresh() {
    rm -rf "$WORK/systemd" "$WORK/local" "$WORK/systemctl.log" "$WORK/fstab"
    mkdir -p "$WORK/systemd" "$WORK/local"
    : > "$WORK/systemctl.log"
    : > "$WORK/fstab"
}

run() {
    OUT=$(PATH="$WORK/bin:$PATH" SYSTEMCTL_LOG="$WORK/systemctl.log" \
          SYSTEMD_DIR="$WORK/systemd" BIN_DIR="$WORK/local" FSTAB="$WORK/fstab" \
          "$SCRIPT" "$@" 2>&1)
    RC=$?
}

install_all() {
    touch "$WORK/systemd/sensor-health-monitor.service" \
          "$WORK/systemd/daily-health-report.timer" \
          "$WORK/systemd/daily-health-report.service" \
          "$WORK/systemd/sensor-health-check.timer" \
          "$WORK/systemd/fsck-sensor-data.service" \
          "$WORK/local/sensor-health-monitor.sh" \
          "$WORK/local/unrelated.sh"
}

# Nothing installed.
fresh
run
expect "clean Pi: exits 0" '[ "$RC" -eq 0 ]'
expect "clean Pi: says there is nothing to remove" 'grep -q "Nothing to remove" <<< "$OUT"'
run --apply
expect "clean Pi, --apply: exits 0 and calls systemctl for nothing" '[ "$RC" -eq 0 ] && [ ! -s "$WORK/systemctl.log" ]'

# Report mode.
fresh; install_all
run
expect "report: exits 1 when something is installed" '[ "$RC" -eq 1 ]'
expect "report: lists the reboot monitor" 'grep -q "installed: sensor-health-monitor.service" <<< "$OUT"'
expect "report: removes nothing" '[ -e "$WORK/systemd/sensor-health-monitor.service" ] && [ -e "$WORK/local/sensor-health-monitor.sh" ]'
expect "report: disables nothing" '! grep -q "disable" "$WORK/systemctl.log"'
expect "report: mentions the unit it leaves alone" 'grep -q "left alone: fsck-sensor-data.service" <<< "$OUT"'

# Apply.
run --apply
expect "apply: exits 0" '[ "$RC" -eq 0 ]'
expect "apply: stops and disables the reboot monitor" 'grep -q "disable --now sensor-health-monitor.service" "$WORK/systemctl.log"'
expect "apply: removes the three retired units" '[ ! -e "$WORK/systemd/sensor-health-monitor.service" ] && [ ! -e "$WORK/systemd/daily-health-report.timer" ] && [ ! -e "$WORK/systemd/daily-health-report.service" ]'
expect "apply: removes the installed script" '[ ! -e "$WORK/local/sensor-health-monitor.sh" ]'
expect "apply: keeps the current health check timer" '[ -e "$WORK/systemd/sensor-health-check.timer" ]'
expect "apply: keeps units it only reports" '[ -e "$WORK/systemd/fsck-sensor-data.service" ]'
expect "apply: keeps unrelated files" '[ -e "$WORK/local/unrelated.sh" ]'
expect "apply: reloads systemd" 'grep -q "daemon-reload" "$WORK/systemctl.log"'
run
expect "second run: nothing left" '[ "$RC" -eq 0 ]'

# fstab advice.
fresh
echo "UUID=abcd /mnt/sensor-data ext4 defaults,data=ordered,barrier=1,noatime 0 2" > "$WORK/fstab"
run
expect "fstab without nofail is pointed out" 'grep -q "no .nofail. option" <<< "$OUT"'
echo "UUID=abcd /mnt/sensor-data ext4 defaults,nofail,noatime 0 2" > "$WORK/fstab"
run
expect "fstab with nofail is not" '! grep -q "nofail" <<< "$OUT"'

run --bogus
expect "unknown option exits 2" '[ "$RC" -eq 2 ]'

echo ""
echo "remove-legacy-monitors: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
