#!/bin/bash
#
# install.sh — run the monitoring site on the Pi as a user-level systemd service.
#
# Run it on the Pi, from a checkout of this repo, as the normal user (no sudo):
#
#   ./site/install.sh
#
# The service runs from the checkout this script is in, wherever that is, and
# reads sensors-config.json from the same checkout. Run it again after moving
# or re-cloning.
#
# It never prints a token. It does not touch Grafana, InfluxDB or the
# Cloudflare Tunnel; pointing the public address at the site is a separate
# step described in site/README.md.

set -euo pipefail

SITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="${CONFIG_DIR:-/mnt/sensor-data/config}"
ENV_FILE="$CONFIG_DIR/soil-site.env"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"

if [ "$(id -u)" -eq 0 ]; then
    echo "Run this as your normal user, not with sudo." >&2
    exit 1
fi
if [ ! -f "$ENV_FILE" ]; then
    mkdir -p "$CONFIG_DIR"
    ( umask 077; cp "$SITE_DIR/soil-site.env.example" "$ENV_FILE" )
    # Start with the token the health checks already read with, if there is one.
    existing=""
    if [ -r "$CONFIG_DIR/panel-health.env" ]; then
        existing="$(grep -m1 '^INFLUX_TOKEN=' "$CONFIG_DIR/panel-health.env" || true)"
    fi
    if [ -n "$existing" ]; then
        grep -v '^INFLUX_TOKEN=' "$ENV_FILE" > "$ENV_FILE.tmp"
        printf '%s\n' "$existing" >> "$ENV_FILE.tmp"
        mv "$ENV_FILE.tmp" "$ENV_FILE"
        echo "Created $ENV_FILE with the token from panel-health.env."
        echo "Better: replace it with a read-only token for the sensor-readings bucket."
    else
        echo "Created $ENV_FILE. Put a read-only InfluxDB token on its INFLUX_TOKEN= line,"
        echo "then run this script again."
        chmod 600 "$ENV_FILE"
        exit 1
    fi
fi
chmod 600 "$ENV_FILE"

if ! grep -q '^INFLUX_TOKEN=.\+' "$ENV_FILE"; then
    echo "INFLUX_TOKEN is empty in $ENV_FILE. Fill it in and run this again." >&2
    exit 1
fi

mkdir -p "$UNIT_DIR"
# The unit file names ~/soil-sensor/site; point it at wherever this checkout is.
sed "s#%h/soil-sensor/site#$SITE_DIR#g" "$SITE_DIR/soil-site.service" > "$UNIT_DIR/soil-site.service"
systemctl --user daemon-reload
systemctl --user enable soil-site.service
systemctl --user restart soil-site.service

linger="$(loginctl show-user "$USER" --property=Linger 2>/dev/null || true)"
if [ "$linger" != "Linger=yes" ]; then
    echo "Note: lingering is off, so the site stops when you log out and will not"
    echo "start at boot. Turn it on once with: sudo loginctl enable-linger $USER"
fi

port="$(grep -m1 '^SITE_PORT=' "$ENV_FILE" | cut -d= -f2- || true)"
port="${port:-8088}"
for _ in 1 2 3 4 5 6 7 8 9 10; do
    if curl -fsS --max-time 3 "http://localhost:$port/healthz" > /dev/null 2>&1; then
        if curl -fsS --max-time 20 "http://localhost:$port/api/status" > /dev/null 2>&1; then
            echo "The site is up and reading InfluxDB: http://$(hostname -I | awk '{print $1}'):$port"
        else
            echo "The site is up on port $port but cannot read InfluxDB. Check the token:"
            echo "  journalctl --user -u soil-site -n 20"
        fi
        exit 0
    fi
    sleep 1
done
echo "The site did not answer on port $port. See: journalctl --user -u soil-site -n 30" >&2
exit 1
