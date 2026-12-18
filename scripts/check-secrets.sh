#!/bin/bash
#
# check-secrets.sh
# Scan tracked files for credentials that must never be committed.
#
# The rule for this repo (AGENTS.md #12): InfluxDB tokens, the Slack webhook
# URL and the Grafana admin password live only on the Pi under
# /mnt/sensor-data/config/ (chmod 600). Scripts read them from the environment;
# systemd units load them with EnvironmentFile=. WiFi and OTA credentials live
# in firmware/src/secrets.h, which is gitignored.
#
# This is the fast, dependency-free check for the mistakes this repo has made
# before. CI also runs gitleaks (.gitleaks.toml) for the general case.
# tests/test-check-secrets.sh proves each rule fires and each placeholder passes.
#
# Usage:
#   ./scripts/check-secrets.sh            # scan tracked files
#   ./scripts/check-secrets.sh --staged   # scan staged changes only
#
# Exit codes:
#   0 - clean
#   1 - a secret (or a pattern that leaks one) was found

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT" || exit 1

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

FINDINGS=0

if [ "${1:-}" = "--staged" ]; then
    mapfile -t FILES < <(git diff --cached --name-only --diff-filter=ACM)
else
    mapfile -t FILES < <(git ls-files)
fi

# Drop files that no longer exist (deleted but still tracked in the index).
EXISTING=()
for FILE in "${FILES[@]}"; do
    [ -f "$FILE" ] && EXISTING+=("$FILE")
done

if [ ${#EXISTING[@]} -eq 0 ]; then
    echo "No files to scan"
    exit 0
fi

# report LABEL GUIDANCE PATTERN [ALLOW]
# A line matching PATTERN is a finding unless it also matches ALLOW, which is
# how documented placeholders (YOUR_TOKEN_HERE, admin:PASS) stay legal.
report() {
    local label=$1
    local guidance=$2
    local pattern=$3
    local allow=${4:-}
    local hits
    hits=$(grep -nEI -e "$pattern" -- "${EXISTING[@]}" 2>/dev/null)
    if [ -n "$allow" ] && [ -n "$hits" ]; then
        hits=$(printf '%s\n' "$hits" | grep -vE -e "$allow")
    fi
    if [ -n "$hits" ]; then
        echo -e "${RED}✗ $label${NC}"
        # shellcheck disable=SC2001
        echo "$hits" | sed 's/^/    /'
        echo -e "    ${YELLOW}→ $guidance${NC}"
        echo ""
        FINDINGS=$((FINDINGS + 1))
    fi
}

# Text that marks a value as a stand-in rather than a credential.
PLACEHOLDER='YOUR_|CHOOSE_|CHANGE_?ME|EXAMPLE|PLACEHOLDER|<[^>]+>'

echo "Scanning ${#EXISTING[@]} tracked files for committed secrets..."
echo ""

# InfluxDB v2 tokens: 88-char base64 ending in '=='.
report "InfluxDB token" \
    "Read it from \$INFLUX_TOKEN; store the value in /mnt/sensor-data/config/ (chmod 600)" \
    '[A-Za-z0-9_-]{60,}=='

# Slack webhook URLs — the placeholder form in the docs is fine.
report "Slack webhook URL" \
    "Store it in /mnt/sensor-data/config/slack_webhook_url (chmod 600)" \
    'hooks\.slack\.com/services/[A-Za-z0-9]+/[A-Za-z0-9]+/[A-Za-z0-9]{10,}'

# systemd units must load secrets from a file, never inline them.
report "Secret inlined in a systemd unit" \
    "Use EnvironmentFile=-/mnt/sensor-data/config/<name>.env instead" \
    '^[[:space:]]*Environment=.*(INFLUX_TOKEN|SLACK_WEBHOOK|_TOKEN|PASSWORD)='

# A real token assigned in a script (placeholders such as YOUR_TOKEN_HERE pass).
report "Hardcoded token assignment" \
    "Read it from the environment instead" \
    '(INFLUX_TOKEN|INFLUX_ADMIN_TOKEN|SLACK_WEBHOOK_URL|GRAFANA_TOKEN)=["'"'"']?[A-Za-z0-9_-]{32,}'

# Private keys, including the PKCS#8 form whose header names no algorithm.
report "Private key material" \
    "Keys belong on the Pi, not in git" \
    'BEGIN ([A-Z]+ )?PRIVATE KEY'

# Firmware credentials belong in firmware/src/secrets.h (gitignored). The
# committed files may only carry the YOUR_... placeholders or an empty string.
report "Firmware credential in a tracked file" \
    "Put the value in firmware/src/secrets.h (gitignored); keep a YOUR_... placeholder here" \
    '#define[[:space:]]+(WIFI_PASSWORD|OTA_PASSWORD|AP_PASSWORD|INFLUX_TOKEN)[[:space:]]+"[^"]+"' \
    "$PLACEHOLDER"

# A literal user:password handed to curl. Scripts get the Grafana login from
# scripts/lib/grafana-auth.sh; docs write -u "\$GRAFANA_USER:\$GRAFANA_PASSWORD".
report "Literal user:password on a curl command" \
    "Use -u \"\$GRAFANA_USER:\$GRAFANA_PASSWORD\" (see scripts/lib/grafana-auth.sh)" \
    '(^|[[:space:]])(-u|--user)[[:space:]]+["'"'"']?[A-Za-z0-9_.@-]+:[^$[:space:]"'"'"'][^[:space:]"'"'"']*' \
    ":(PASS|PASSWORD)([\"'[:space:]]|\$)|$PLACEHOLDER"

# The Grafana factory password as a default, or any admin password in a config.
report "Grafana admin password in a tracked file" \
    "No default password: read GRAFANA_PASSWORD from the environment or panel-health.env" \
    '(GRAFANA_PASS(WORD)?(=|:-)["'"'"']?admin(["'"'"'}[:space:]]|$))|(getenv\(["'"'"']GRAFANA_PASS(WORD)?["'"'"'],[[:space:]]*["'"'"'][^"'"'"']+["'"'"'])|(^[[:space:]]*admin_password[[:space:]]*=[[:space:]]*[^[:space:]])|(GF_SECURITY_ADMIN_PASSWORD[=:][[:space:]]*[^$[:space:]])' \
    "$PLACEHOLDER"

# InfluxDB first-run credentials in a docker command or compose file.
report "InfluxDB init password or token" \
    "Use a placeholder in docs; real values go in an env file on the Pi (chmod 600)" \
    'DOCKER_INFLUXDB_INIT_(PASSWORD|ADMIN_TOKEN)[=:][[:space:]]*[^$[:space:]\\]' \
    "$PLACEHOLDER"

# Tokens with a recognisable prefix: Grafana service account, Slack, GitHub,
# and the base64 JSON blob cloudflared takes as a tunnel token.
report "Service token (Grafana / Slack / GitHub / Cloudflare tunnel)" \
    "Revoke it, then keep the replacement on the Pi or in the service's own secret store" \
    '(glsa_[A-Za-z0-9]{32}_[A-Fa-f0-9]{8})|(xox[abposr]-[A-Za-z0-9-]{10,})|(gh[pousr]_[A-Za-z0-9]{36,})|(github_pat_[A-Za-z0-9_]{40,})|(eyJhIjoi[A-Za-z0-9+/_=-]{40,})'

if [ "$FINDINGS" -eq 0 ]; then
    echo -e "${GREEN}✓ No committed secrets found${NC}"
    exit 0
fi

echo -e "${RED}✗ $FINDINGS secret pattern(s) found${NC}"
echo "  Remove the value, rotate the credential, and read it from the"
echo "  environment (see AGENTS.md 'Committing secrets')."
exit 1
