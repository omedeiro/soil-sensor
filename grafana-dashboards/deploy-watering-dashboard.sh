#!/bin/bash
# Deploy Watering History dashboard to Grafana on Raspberry Pi

set -e

DASHBOARD_FILE="watering-history.json"
PI_HOST="omedeiro@10.128.198.28"

echo "🚰 Deploying Watering History Dashboard"
echo "========================================"
echo ""

# Check if dashboard file exists
if [ ! -f "$DASHBOARD_FILE" ]; then
  echo "❌ Error: $DASHBOARD_FILE not found"
  echo "Run this script from grafana-dashboards/ directory"
  exit 1
fi

echo "Step 1: Copying dashboard to Raspberry Pi..."
scp "$DASHBOARD_FILE" "${PI_HOST}:/tmp/"
echo "✅ Copied to /tmp/$DASHBOARD_FILE"
echo ""

echo "Step 2: Moving to Grafana dashboards directory..."
ssh "$PI_HOST" "sudo cp /tmp/$DASHBOARD_FILE /mnt/sensor-data/grafana/dashboards/ && \
  sudo chown grafana:grafana /mnt/sensor-data/grafana/dashboards/$DASHBOARD_FILE"
echo "✅ Moved to /mnt/sensor-data/grafana/dashboards/"
echo ""

echo "Step 3: Importing to Grafana via API..."
# The shared upload script does the import and reads the Grafana credentials
# from /mnt/sensor-data/config/panel-health.env on the Pi (no password here).
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if (cd "$REPO_ROOT" && ./scripts/upload-dashboard-to-pi.sh "$DASHBOARD_FILE"); then
  echo "✅ Dashboard successfully deployed!"
  echo ""
  echo "🌐 View at: https://soil.owenmedeiros.com"
  echo "📊 Dashboard: 🚰 Watering History"
  echo ""
  echo "The dashboard will:"
  echo "  • Detect watering events (15%+ moisture increase)"
  echo "  • Show watering timeline for all sensors"
  echo "  • Display time since last watered for each plant"
  echo "  • Visualize watering patterns by day/hour"
else
  echo "⚠️  Import failed. See the message above."
  exit 1
fi
