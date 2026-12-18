#!/bin/bash
#
# test-check-secrets.sh
# Proves scripts/check-secrets.sh catches each kind of credential it claims to,
# and lets the documented placeholders through.
#
# Each case is written into a throwaway git repo and scanned there. The sample
# credentials are fake and are assembled at run time from two halves, so this
# file never contains a line the scanner (or gitleaks) would report.
#
# Usage: ./tests/test-check-secrets.sh
# Exit codes: 0 all cases behave, 1 otherwise

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/repo/scripts"
cp "$REPO_ROOT/scripts/check-secrets.sh" "$WORK/repo/scripts/"
cd "$WORK/repo" || exit 1
git init -q .
git add scripts/check-secrets.sh

PASSED=0
FAILED=0

rep() { # rep CHAR COUNT
    local out=""
    while [ "${#out}" -lt "$2" ]; do out+=$1; done
    printf '%s' "$out"
}

scan() { # scan CONTENT [ARGS...] -> sets OUT and RC
    local content=$1
    shift
    printf '%s\n' "$content" > sample.txt
    git add sample.txt
    OUT=$(./scripts/check-secrets.sh "$@" 2>&1)
    RC=$?
    git rm -q --cached sample.txt
    rm -f sample.txt
}

fires() { # fires NAME LABEL CONTENT
    scan "$3"
    if [ "$RC" -eq 1 ] && grep -qF "$2" <<< "$OUT"; then
        PASSED=$((PASSED + 1))
    else
        FAILED=$((FAILED + 1))
        echo "✗ not caught: $1 (expected \"$2\", exit $RC)"
    fi
}

passes() { # passes NAME CONTENT
    scan "$2"
    if [ "$RC" -eq 0 ]; then
        PASSED=$((PASSED + 1))
    else
        FAILED=$((FAILED + 1))
        echo "✗ false alarm: $1"
        # shellcheck disable=SC2001
        echo "$OUT" | sed 's/^/    /'
    fi
}

X32=$(rep a 32)
HEX8=$(rep f 8)

# ── Must be caught ───────────────────────────────────────────────────────────

fires "InfluxDB token" "InfluxDB token" \
    "token: $(rep A 86)=""="
fires "Slack webhook" "Slack webhook URL" \
    "https://hooks.slack"".com/services/T0000/B0000/$(rep x 24)"
fires "token inlined in a systemd unit" "Secret inlined in a systemd unit" \
    "Environment""=INFLUX_TOKEN=abc"
fires "token assigned in a script" "Hardcoded token assignment" \
    "INFLUX_TOKEN""=$(rep b 40)"
fires "OpenSSH private key" "Private key material" \
    "-----BEGIN OPENSSH ""PRIVATE KEY-----"
fires "PKCS#8 private key" "Private key material" \
    "-----BEGIN ""PRIVATE KEY-----"
fires "WiFi password define" "Firmware credential" \
    "#define WIFI_PASSWORD       \"""not-a-placeholder\""
fires "OTA password define" "Firmware credential" \
    "#define OTA_PASSWORD \"""hunter2hunter2\""
fires "InfluxDB token define" "Firmware credential" \
    "#define INFLUX_TOKEN \"""short-but-real\""
fires "curl with a literal login" "Literal user:password" \
    "curl -X POST -""u admin:admin http://localhost:3000/api/x"
fires "literal login on a continuation line" "Literal user:password" \
    "  -""u 'admin:admin' \\"
fires "curl long option with a literal login" "Literal user:password" \
    "curl --us""er \"bob:s3cret\" http://localhost:3000"
fires "Grafana default in a shell script" "Grafana admin password" \
    "GRAFANA_PASS=\"\${GRAFANA_PASS"":-admin}\""
fires "Grafana password assigned" "Grafana admin password" \
    "GRAFANA_PASSWORD""=admin"
fires "Grafana default in Python" "Grafana admin password" \
    "GRAFANA_PASSWORD = os.getenv('GRAFANA_PASSWORD'"", 'admin')"
fires "admin_password in grafana.ini" "Grafana admin password" \
    "admin_password ""= admin"
fires "GF_SECURITY_ADMIN_PASSWORD in compose" "Grafana admin password" \
    "      - GF_SECURITY_ADMIN_PASSWORD""=hunter2"
fires "InfluxDB init password" "InfluxDB init password" \
    "     -e DOCKER_INFLUXDB_INIT_PASSWORD""=hunter2 \\"
fires "InfluxDB init admin token" "InfluxDB init password" \
    "      DOCKER_INFLUXDB_INIT_ADMIN_TOKEN"": abc123"
fires "Grafana service account token" "Service token" \
    "gl""sa_${X32}_${HEX8}"
fires "Slack bot token" "Service token" \
    "xo""xb-0000000000-$(rep c 12)"
fires "GitHub token" "Service token" \
    "gh""p_$(rep d 36)"
fires "Cloudflare tunnel token" "Service token" \
    "cloudflared tunnel run --token eyJh""IjoiN$(rep e 60)"

# ── Must be let through ──────────────────────────────────────────────────────

passes "firmware placeholders" \
    "#define WIFI_PASSWORD       \"YOUR_WIFI_PASSWORD\"
#define OTA_PASSWORD        \"YOUR_OTA_PASSWORD\"
#define AP_PASSWORD         \"\"     // leave empty for an open AP"
passes "curl with variables" \
    "curl -u \"\$GRAFANA_USER:\$GRAFANA_PASSWORD\" http://localhost:3000/api/x
curl -u \"\${GRAFANA_USER}:\${GRAFANA_PASSWORD}\" http://localhost:3000/api/x"
passes "curl with a PASS placeholder" \
    "curl -u admin:PASS -X POST -H 'Content-Type: application/json' http://x"
passes "other commands that take -u" \
    "sort -u names.txt
set -u
git push -u origin main
diff -u old.txt new.txt
sudo -u grafana ls /var/lib/grafana"
passes "Grafana password from the environment" \
    "GRAFANA_PASSWORD=\"\${GRAFANA_PASSWORD:-}\"
GRAFANA_PASSWORD=\$GRAFANA_PASSWORD_INPUT
GRAFANA_PASSWORD=YOUR_GRAFANA_ADMIN_PASSWORD
GRAFANA_USER=admin
GRAFANA_PASSWORD = os.getenv('GRAFANA_PASSWORD', '')"
passes "InfluxDB init placeholders" \
    "     -e DOCKER_INFLUXDB_INIT_PASSWORD=CHOOSE_A_NEW_PASSWORD \\
     -e DOCKER_INFLUXDB_INIT_ADMIN_TOKEN=YOUR_ADMIN_TOKEN_HERE \\
      - DOCKER_INFLUXDB_INIT_PASSWORD=\${INFLUX_INIT_PASSWORD}"
passes "token placeholders and EnvironmentFile" \
    "INFLUX_TOKEN=YOUR_INFLUX_TOKEN
EnvironmentFile=-/mnt/sensor-data/config/panel-health.env
https://hooks.slack.com/services/YOUR/WEBHOOK/URL"

# ── --staged looks only at what is staged ────────────────────────────────────

printf '%s\n' "GRAFANA_PASSWORD""=admin" > staged.txt
git add staged.txt
OUT=$(./scripts/check-secrets.sh --staged 2>&1)
RC=$?
if [ "$RC" -eq 1 ] && grep -qF "staged.txt" <<< "$OUT"; then
    PASSED=$((PASSED + 1))
else
    FAILED=$((FAILED + 1))
    echo "✗ --staged missed a staged secret (exit $RC)"
fi
git rm -q --cached staged.txt
OUT=$(./scripts/check-secrets.sh --staged 2>&1)
RC=$?
if [ "$RC" -eq 0 ]; then
    PASSED=$((PASSED + 1))
else
    FAILED=$((FAILED + 1))
    echo "✗ --staged reported a file that is not staged (exit $RC)"
fi

echo ""
echo "check-secrets self-test: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
