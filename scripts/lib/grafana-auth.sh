#!/bin/bash
#
# grafana-auth.sh — sourced, not executed.
#
# Gives a script Grafana admin credentials without a password ever being
# written into the repo. There is deliberately no built-in default: a script
# that falls back to Grafana's factory password keeps working only for as long
# as that password is never changed, which is the wrong incentive.
#
# Lookup order for the password:
#   1. $GRAFANA_PASSWORD in the environment ($GRAFANA_PASS is still accepted)
#   2. GRAFANA_PASSWORD= in $GRAFANA_ENV_FILE
#      (default /mnt/sensor-data/config/panel-health.env, the chmod 600 file
#      install-panel-health-monitor.sh writes on the Pi)
#
# Usage:
#   . "$REPO_ROOT/scripts/lib/grafana-auth.sh"
#   grafana_auth_load || exit 1
#   curl -u "$GRAFANA_USER:$GRAFANA_PASSWORD" ...

GRAFANA_ENV_FILE="${GRAFANA_ENV_FILE:-/mnt/sensor-data/config/panel-health.env}"

# Print the value of KEY from a KEY=value env file (systemd EnvironmentFile
# format). The file is parsed, never sourced, so nothing in it is executed.
grafana_auth_env_value() {
    local key=$1 file=$2 value
    [ -r "$file" ] || return 1
    value=$(grep -m1 "^${key}=" "$file" | cut -d= -f2-) || return 1
    value=${value%$'\r'}
    case "$value" in
        \"*\") value=${value#\"}; value=${value%\"} ;;
        \'*\') value=${value#\'}; value=${value%\'} ;;
    esac
    [ -n "$value" ] || return 1
    printf '%s' "$value"
}

grafana_auth_load() {
    GRAFANA_USER="${GRAFANA_USER:-}"
    GRAFANA_PASSWORD="${GRAFANA_PASSWORD:-${GRAFANA_PASS:-}}"

    if [ -z "$GRAFANA_PASSWORD" ]; then
        GRAFANA_PASSWORD=$(grafana_auth_env_value GRAFANA_PASSWORD "$GRAFANA_ENV_FILE") || GRAFANA_PASSWORD=""
        if [ -n "$GRAFANA_PASSWORD" ] && [ -z "$GRAFANA_USER" ]; then
            GRAFANA_USER=$(grafana_auth_env_value GRAFANA_USER "$GRAFANA_ENV_FILE") || GRAFANA_USER=""
        fi
    fi
    GRAFANA_USER="${GRAFANA_USER:-admin}"

    if [ -z "$GRAFANA_PASSWORD" ]; then
        {
            echo "ERROR: no Grafana password."
            echo "  Set GRAFANA_PASSWORD in the environment (and GRAFANA_USER if it is not admin),"
            echo "  or put GRAFANA_USER= and GRAFANA_PASSWORD= lines in $GRAFANA_ENV_FILE (chmod 600)."
            echo "  There is no default on purpose; see scripts/lib/grafana-auth.sh."
        } >&2
        return 1
    fi
    export GRAFANA_USER GRAFANA_PASSWORD
}
