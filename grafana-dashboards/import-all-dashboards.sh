#!/bin/bash
# Import all dashboards to Grafana on Raspberry Pi
# Uses the proven /api/dashboards/db endpoint (same as upload-dashboard-to-pi.sh)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GRAFANA_URL="${GRAFANA_URL:-http://10.128.198.28:3000}"

# Credentials come from the environment or panel-health.env; never a default.
# shellcheck source=../scripts/lib/grafana-auth.sh
. "$SCRIPT_DIR/../scripts/lib/grafana-auth.sh"
grafana_auth_load || exit 1

# Dashboard files to import
DASHBOARDS=(
  "alerts-overview.json"
  "mobile-summary.json"
  "rpi-health.json"
  "sensor-details.json"
  "sensor-explorer.json"
  "soil-moisture-main.json"
  "system-health.json"
  "watering-history.json"
)

echo "🚀 Importing Grafana dashboards..."
echo "Target: $GRAFANA_URL"
echo ""

for dashboard in "${DASHBOARDS[@]}"; do
  echo "📊 Importing $dashboard..."

  # Build payload via SSH on the Pi (avoids shell quoting issues with large JSON)
  payload=$(jq -n \
    --argjson dashboard "$(cat "$SCRIPT_DIR/$dashboard")" \
    '{
      dashboard: $dashboard,
      overwrite: true
    }')

  response=$(curl -s -X POST \
    -H "Content-Type: application/json" \
    -u "$GRAFANA_USER:$GRAFANA_PASSWORD" \
    -d "$payload" \
    "$GRAFANA_URL/api/dashboards/db")

  if echo "$response" | grep -q '"status":"success"'; then
    echo "✅ $dashboard imported successfully"
  elif echo "$response" | grep -q '"uid"'; then
    echo "✅ $dashboard imported successfully"
  else
    echo "❌ Failed to import $dashboard"
    echo "   Response: $response"
  fi
  echo ""
done

echo "✨ Dashboard import complete!"
echo "📈 View dashboards: $GRAFANA_URL/dashboards"
