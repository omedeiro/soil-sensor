#!/bin/bash

# Upload the generated dashboards to Grafana on Raspberry Pi
# This script copies each dashboard file and imports it via the Grafana API
#
# Usage:
#   ./upload-dashboard-to-pi.sh                      # both generated dashboards
#   ./upload-dashboard-to-pi.sh sensor-explorer.json # just one of them
#
# Grafana credentials are read on the Pi from
# /mnt/sensor-data/config/panel-health.env (GRAFANA_USER / GRAFANA_PASSWORD).
# To use different ones for a single run, set GRAFANA_PASSWORD (and optionally
# GRAFANA_USER) in the environment here; they are sent over ssh's stdin, not on
# a command line. There is no built-in default.

PI_USER="omedeiro"
# The Pi is on DHCP; override with PI_HOST=<ip> if its lease changes.
PI_HOST="${PI_HOST:-10.128.198.28}"

# The dashboards scripts/generate-dashboard.py writes
DASHBOARDS=(
  "soil-moisture-main.json"
  "sensor-explorer.json"
)

if [ "$#" -gt 0 ]; then
    DASHBOARDS=("$@")
fi

status=0

for name in "${DASHBOARDS[@]}"; do
    name=$(basename "$name")
    dashboard_file="grafana-dashboards/$name"

    if [ ! -f "$dashboard_file" ]; then
        echo "✗ $dashboard_file not found — run ./scripts/generate-dashboard.py first"
        status=1
        continue
    fi

    echo "Copying $name to Raspberry Pi..."
    if ! scp "$dashboard_file" "${PI_USER}@${PI_HOST}:/tmp/$name"; then
        echo "✗ Failed to copy $name"
        status=1
        continue
    fi

    echo "Importing $name into Grafana..."
    {
        # Optional one-run override from this machine. %q keeps any character
        # in the password from being interpreted by the remote shell.
        printf 'GRAFANA_USER=%q\nGRAFANA_PASSWORD=%q\n' \
            "${GRAFANA_USER:-}" "${GRAFANA_PASSWORD:-}"
        cat <<'ENDSSH'
    NAME="$1"
    ENV_FILE=/mnt/sensor-data/config/panel-health.env

    env_value() {
        grep -m1 "^$1=" "$ENV_FILE" 2>/dev/null | cut -d= -f2- | sed -e 's/\r$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
    }
    if [ -z "$GRAFANA_PASSWORD" ]; then
        GRAFANA_PASSWORD=$(env_value GRAFANA_PASSWORD)
        [ -n "$GRAFANA_USER" ] || GRAFANA_USER=$(env_value GRAFANA_USER)
    fi
    GRAFANA_USER="${GRAFANA_USER:-admin}"
    if [ -z "$GRAFANA_PASSWORD" ]; then
        echo "✗ No Grafana password: add GRAFANA_USER= and GRAFANA_PASSWORD= to $ENV_FILE on the Pi (chmod 600)," >&2
        echo "  or set GRAFANA_PASSWORD in the environment for this run." >&2
        rm -f "/tmp/$NAME"
        exit 1
    fi

    # Create API payload (wrap dashboard in required format, include folder)
    PAYLOAD=$(jq -n \
      --argjson dashboard "$(cat "/tmp/$NAME")" \
      '{"dashboard": $dashboard, "overwrite": true, "message": "Auto-updated dashboard"}')
    echo "$PAYLOAD" > /tmp/payload.json

    # Import to Grafana
    RESPONSE=$(curl -s -X POST \
        -H "Content-Type: application/json" \
        -u "$GRAFANA_USER:$GRAFANA_PASSWORD" \
        -d @/tmp/payload.json \
        http://localhost:3000/api/dashboards/db)

    # Clean up before reporting, so a failure still leaves /tmp tidy
    rm -f "/tmp/$NAME" /tmp/payload.json

    # Check if successful
    if echo "$RESPONSE" | grep -q '"status":"success"'; then
        echo "✓ $NAME imported successfully"
        echo "$RESPONSE" | grep -o '"url":"[^"]*"'
    else
        echo "✗ Import failed for $NAME:"
        echo "$RESPONSE"
        exit 1
    fi
ENDSSH
    } | ssh "${PI_USER}@${PI_HOST}" 'bash -s' "$name" || status=1
done

if [ "$status" -eq 0 ]; then
    echo "✓ Dashboard upload complete!"
else
    echo "✗ One or more dashboards failed to upload"
fi

exit $status
