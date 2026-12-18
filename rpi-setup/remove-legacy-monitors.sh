#!/bin/bash
#
# remove-legacy-monitors.sh
# Run ON THE PI. Finds monitoring units this repository used to install and no
# longer ships, and removes them.
#
# Deleting a script from the repository does not stop a copy that is already
# installed. Two of the removed pieces matter:
#
#   sensor-health-monitor   A root service that restarts InfluxDB/Grafana and
#                           reboots the Pi after three failed checks. It also
#                           counts a full disk or a hot CPU as a failure, and
#                           keeps its "rebooted in the last 24h" record in
#                           /var/run, which a reboot erases. So a full disk
#                           means a reboot every few minutes.
#   daily-health-report     Reports on four hard-coded sensors out of nine.
#                           After a `git pull` its unit points at a script that
#                           no longer exists.
#
# Usage:
#   ./remove-legacy-monitors.sh           # report what is installed, change nothing
#   sudo ./remove-legacy-monitors.sh --apply
#
# Exit codes: 0 nothing to do or everything removed, 1 something is installed
# (report mode) or could not be removed, 2 bad usage

set -uo pipefail

SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
BIN_DIR="${BIN_DIR:-/usr/local/bin}"
FSTAB="${FSTAB:-/etc/fstab}"

APPLY=false
case "${1:-}" in
    "")        ;;
    --apply)   APPLY=true ;;
    -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)         echo "Unknown option: $1 (use --apply or no argument)" >&2; exit 2 ;;
esac

# Units to remove, and files that were installed alongside them.
UNITS=(
    sensor-health-monitor.service
    daily-health-report.timer
    daily-health-report.service
)
FILES=(
    "$BIN_DIR/sensor-health-monitor.sh"
)

# Installed by install-filesystem-protection.sh, which is gone from the repo.
# These are reported and left alone: removing them needs a look at the Pi first.
REPORT_ONLY_UNITS=(
    fsck-sensor-data.service
    influxdb-sync.timer
    influxdb-sync.service
)

FOUND=0
FAILED=0

for unit in "${UNITS[@]}"; do
    [[ -e "$SYSTEMD_DIR/$unit" ]] || continue
    FOUND=$((FOUND + 1))
    state=$(systemctl is-active "$unit" 2>/dev/null || true)
    if [[ "$APPLY" != "true" ]]; then
        echo "installed: $unit (${state:-unknown})"
        continue
    fi
    echo "removing:  $unit (${state:-unknown})"
    systemctl disable --now "$unit" > /dev/null 2>&1 || true
    if ! rm -f "$SYSTEMD_DIR/$unit"; then
        echo "  could not remove $SYSTEMD_DIR/$unit (run with sudo)" >&2
        FAILED=$((FAILED + 1))
    fi
done

for file in "${FILES[@]}"; do
    [[ -e "$file" ]] || continue
    FOUND=$((FOUND + 1))
    if [[ "$APPLY" != "true" ]]; then
        echo "installed: $file"
        continue
    fi
    echo "removing:  $file"
    if ! rm -f "$file"; then
        echo "  could not remove $file (run with sudo)" >&2
        FAILED=$((FAILED + 1))
    fi
done

if [[ "$APPLY" == "true" && $FOUND -gt 0 ]]; then
    systemctl daemon-reload > /dev/null 2>&1 || true
    systemctl reset-failed > /dev/null 2>&1 || true
fi

for unit in "${REPORT_ONLY_UNITS[@]}"; do
    [[ -e "$SYSTEMD_DIR/$unit" ]] && echo "left alone: $unit (from the removed install-filesystem-protection.sh)"
done

# That script also rewrote the /mnt/sensor-data line in fstab without nofail.
# Without nofail, a missing or failed USB drive stops the Pi from booting.
if [[ -r "$FSTAB" ]]; then
    line=$(grep -E '^[^#].*[[:space:]]/mnt/sensor-data[[:space:]]' "$FSTAB" | head -1)
    if [[ -n "$line" && "$line" != *nofail* ]]; then
        echo "check:     the /mnt/sensor-data line in $FSTAB has no 'nofail' option."
        echo "           If the drive is ever missing the Pi will wait at boot instead of starting."
    fi
fi

if [[ $FOUND -eq 0 ]]; then
    echo "Nothing to remove: none of the retired monitors are installed."
    exit 0
fi
if [[ "$APPLY" != "true" ]]; then
    echo ""
    echo "$FOUND item(s) installed. Remove them with: sudo $0 --apply"
    exit 1
fi
[[ $FAILED -eq 0 ]] || exit 1
echo "Removed $FOUND item(s)."
exit 0
