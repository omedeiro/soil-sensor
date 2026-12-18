#!/bin/bash
#
# install-backup.sh
# Install (or audit) the nightly backup on the Raspberry Pi.
#
#   sensor-backup.sh        the backup itself            -> /usr/local/bin
#   restore-influxdb.sh     the matching restore         -> /usr/local/bin
#   sensor-backup.service   runs the backup as root      -> /etc/systemd/system
#   sensor-backup.timer     every night at 03:00         -> /etc/systemd/system
#
# Safe to run again: it refreshes the installed copies from this checkout and
# never overwrites /mnt/sensor-data/config/backup.env once it exists. Run it
# after every `git pull` that touches the backup, because the unit runs the
# copy in /usr/local/bin, not the checkout.
#
# Usage:
#   ./install-backup.sh --check     # audit only, no sudo, no changes
#   sudo ./install-backup.sh        # install or refresh
#
# Exit codes: 0 installed / nothing missing, 1 something required is missing
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="${BIN_DIR:-/usr/local/bin}"
UNIT_DEST="${UNIT_DEST:-/etc/systemd/system}"
CONFIG_DIR="${CONFIG_DIR:-/mnt/sensor-data/config}"
LOG_DIR="${LOG_DIR:-/mnt/sensor-data/logs}"
ENV_FILE="$CONFIG_DIR/backup.env"

# source (relative to this directory) : installed path
FILES=(
    "scripts/sensor-backup.sh:$BIN_DIR/sensor-backup.sh"
    "scripts/restore-influxdb.sh:$BIN_DIR/restore-influxdb.sh"
    "systemd/sensor-backup.service:$UNIT_DEST/sensor-backup.service"
    "systemd/sensor-backup.timer:$UNIT_DEST/sensor-backup.timer"
)

ok()   { echo "  ✓ $*"; }
warn() { echo "  ⚠ $*"; }
bad()  { echo "  ✗ $*"; }
die()  { echo "✗ $*" >&2; exit 1; }

MODE="install"
case "${1:-}" in
    --check) MODE="check" ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    "") ;;
    *) die "Unknown argument: $1 (try --check or --help)" ;;
esac

env_value() {   # env_value KEY -> value of an uncommented KEY= line in backup.env
    [ -r "$ENV_FILE" ] || return 0
    grep -m1 "^$1=" "$ENV_FILE" 2>/dev/null | cut -d= -f2- | tr -d '"'"'" || true
}

# What is configured, the same for both modes. Sets MISSING=1 for anything the
# backup cannot run without; the rest are warnings.
report() {
    MISSING=0

    echo "── Installed files ─────────────────────────────────────────"
    local pair src dest
    for pair in "${FILES[@]}"; do
        src="$SCRIPT_DIR/${pair%%:*}"
        dest="${pair#*:}"
        if [ ! -f "$dest" ]; then
            bad "$dest is not installed"; MISSING=1
        elif ! cmp -s "$src" "$dest"; then
            bad "$dest differs from this checkout (run: sudo $0)"; MISSING=1
        else
            ok "$dest"
        fi
    done

    echo "── Timer ───────────────────────────────────────────────────"
    local state active
    state=$(systemctl is-enabled sensor-backup.timer 2>/dev/null | head -1) || true
    active=$(systemctl is-active sensor-backup.timer 2>/dev/null | head -1) || true
    if [ "${state:-}" = "enabled" ] && [ "${active:-}" = "active" ]; then
        ok "sensor-backup.timer is enabled and active"
    else
        bad "sensor-backup.timer is ${state:-not-found}/${active:-inactive}: no backup will run"; MISSING=1
    fi

    echo "── Tools ───────────────────────────────────────────────────"
    if command -v influx >/dev/null 2>&1; then
        ok "influx CLI found"
    else
        bad "influx CLI not found (run: sudo bash $SCRIPT_DIR/install-influx-cli.sh)"; MISSING=1
    fi
    if command -v restic >/dev/null 2>&1; then
        ok "restic found"
    else
        warn "restic not found: no off-device copy is possible (sudo apt install restic)"
    fi

    echo "── Settings ($ENV_FILE) ──"
    if [ ! -e "$ENV_FILE" ]; then
        warn "the file does not exist yet"
    elif [ ! -r "$ENV_FILE" ]; then
        warn "the file is not readable by $(id -un): settings not checked"
        return
    fi
    local repository password_file
    repository=$(env_value RESTIC_REPOSITORY)
    password_file=$(env_value RESTIC_PASSWORD_FILE)
    if [ -z "$repository" ]; then
        warn "RESTIC_REPOSITORY is not set: backups stay on the drive they protect"
    elif [ -z "$password_file" ]; then
        bad "RESTIC_REPOSITORY is set but RESTIC_PASSWORD_FILE is not: every backup will fail"; MISSING=1
    elif [ ! -e "$password_file" ]; then
        bad "RESTIC_PASSWORD_FILE points at $password_file, which does not exist"; MISSING=1
    else
        ok "off-device copy configured"
    fi
    if [ -n "$(env_value BACKUP_HEARTBEAT_URL)" ]; then
        ok "BACKUP_HEARTBEAT_URL set: a missed night is noticed from outside"
    else
        warn "BACKUP_HEARTBEAT_URL is not set: nothing notices a night with no backup at all"
    fi
}

if [ "$MODE" = "check" ]; then
    report
    echo ""
    if [ "$MISSING" -eq 0 ]; then
        echo "Nothing required is missing."
        exit 0
    fi
    echo "Something required is missing (see ✗ above)."
    exit 1
fi

# ── Install ──────────────────────────────────────────────────────────────────
[ -w "$BIN_DIR" ] && [ -w "$UNIT_DEST" ] || die "Cannot write to $BIN_DIR and $UNIT_DEST. Run with sudo."

echo "── Installing ──────────────────────────────────────────────"
for pair in "${FILES[@]}"; do
    src="$SCRIPT_DIR/${pair%%:*}"
    dest="${pair#*:}"
    [ -f "$src" ] || die "$src is missing from this checkout"
    case "$dest" in
        *.sh) install -m 755 "$src" "$dest" ;;
        *)    install -m 644 "$src" "$dest" ;;
    esac
    ok "$dest"
done

mkdir -p "$LOG_DIR"

if [ ! -e "$ENV_FILE" ] && [ -d "$CONFIG_DIR" ]; then
    ( umask 077
      cat > "$ENV_FILE" <<'EOF'
# Settings for the nightly backup (sensor-backup.sh). Keep this file chmod 600.
# Remove the leading '#' from a line to use it.

# Operator token for `influx backup`. Without it the INFLUX_TOKEN in
# panel-health.env is used.
#INFLUX_ADMIN_TOKEN=

# Off-device copy. Without these two the backups stay on the same drive as the
# live data. KEEP A COPY OF THE PASSWORD SOMEWHERE ELSE (a password manager):
# the repository cannot be read without it, and the file below is on the drive.
#RESTIC_REPOSITORY=sftp:user@nas:/backups/soil-sensor
#RESTIC_PASSWORD_FILE=/mnt/sensor-data/config/restic-password

# Credentials for an S3-compatible or B2 repository, if you use one.
#AWS_ACCESS_KEY_ID=
#AWS_SECRET_ACCESS_KEY=

# Pinged after every backup in which every step succeeded, so an outside
# service (e.g. a healthchecks.io check with a 1 day period) notices a night
# with no backup.
#BACKUP_HEARTBEAT_URL=

# Restore the new backup into a scratch bucket to prove it works:
# weekly (default, on Sundays) | always | never
#BACKUP_VERIFY=weekly
EOF
    )
    # Owned by whoever owns the config directory, like the files next to it.
    chown --reference="$CONFIG_DIR" "$ENV_FILE" 2>/dev/null || true
    ok "$ENV_FILE created (every setting commented out)"
fi

systemctl daemon-reload
systemctl enable --now sensor-backup.timer >/dev/null
echo ""

report
echo ""
echo "Next:"
echo "  1. Run one backup now and read the result:"
echo "       sudo systemctl start sensor-backup.service; tail -40 $LOG_DIR/backup.log"
echo "  2. Rehearse a restore (changes nothing):"
echo "       sudo restore-influxdb.sh --verify"
echo "  3. Off-device copy and heartbeat: see 'Backup and Restore' in rpi-setup/RECOVERY.md"
[ "$MISSING" -eq 0 ]
