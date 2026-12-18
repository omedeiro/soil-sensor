#!/bin/bash
#
# send-slack-alert.sh
# Generic Slack webhook notification sender with rate limiting and retry logic
#
# Usage:
#   ./send-slack-alert.sh "Simple message"
#   ./send-slack-alert.sh --severity critical --title "Alert Title" --message "Detailed message"
#   ./send-slack-alert.sh --from-json /path/to/report.json
#
# Configuration:
#   SLACK_WEBHOOK_URL can be set via:
#   1. File: /mnt/sensor-data/config/slack_webhook_url (recommended)
#   2. Environment variable: SLACK_WEBHOOK_URL
#   3. Command line: --webhook URL
#

set -euo pipefail

# Configuration
WEBHOOK_FILE="${SLACK_WEBHOOK_FILE:-/mnt/sensor-data/config/slack_webhook_url}"
# Rate-limit markers live on persistent storage when available, so a reboot
# cannot reset a long (e.g. daily) suppression window and cause an alert storm.
if [[ -z "${RATE_LIMIT_DIR:-}" ]]; then
    if [[ -d /mnt/sensor-data ]]; then
        RATE_LIMIT_DIR="/mnt/sensor-data/slack-rate-limit"
    else
        RATE_LIMIT_DIR="/tmp/slack-rate-limit"
    fi
fi
RATE_LIMIT_SECONDS="${SLACK_RATE_LIMIT_SECONDS:-300}"  # default: 5 minutes
MAX_RETRIES=3
RETRY_DELAY=5  # seconds
# Upper bounds on one delivery attempt. Without them a Slack endpoint that
# accepts the connection and then says nothing holds the calling check, and
# its systemd timer, for ever. Worst case for a whole send is about
# 3 x 20s + 15s of back-off.
CONNECT_TIMEOUT="${SLACK_CONNECT_TIMEOUT:-10}"
MAX_TIME="${SLACK_MAX_TIME:-20}"

# Default values
SEVERITY="info"
TITLE=""
MESSAGE=""
WEBHOOK_URL=""
FROM_JSON=""
TOPIC="general"

# Severity -> color / emoji.
# Implemented with `case` rather than associative arrays so the script runs on
# bash 3.2 (macOS) as well as bash 5 (Raspberry Pi).
severity_color() {
    case "$1" in
        info)     echo "#36a64f" ;;  # Green
        warning)  echo "#ff9900" ;;  # Orange
        critical) echo "#ff0000" ;;  # Red
        success)  echo "#00ff00" ;;  # Bright green
        *)        return 1 ;;
    esac
}

severity_emoji() {
    case "$1" in
        info)     echo ":information_source:" ;;
        warning)  echo ":warning:" ;;
        critical) echo ":rotating_light:" ;;
        success)  echo ":white_check_mark:" ;;
        *)        return 1 ;;
    esac
}

# Usage help
usage() {
    cat << EOF
Usage: $0 [OPTIONS] [MESSAGE]

Send notifications to Slack with rate limiting and retry logic.

OPTIONS:
    --severity LEVEL    Set severity: info, warning, critical, success (default: info)
    --title TITLE       Alert title (appears as attachment title)
    --message TEXT      Alert message (detailed description)
    --topic TOPIC       Rate limit topic (default: general)
    --rate-limit-seconds N
                        Suppression window for this topic in seconds
                        (default: 300; use 86400 for max one alert per day)
    --webhook URL       Override webhook URL
    --from-json FILE    Load message from JSON report
    --no-rate-limit     Bypass rate limiting (use with caution)
    --dry-run           Print the payload instead of sending to Slack
    --help              Show this help message

POSITIONAL:
    MESSAGE             Simple text message (shorthand for --message)

EXAMPLES:
    # Simple message
    $0 "Sensor offline: sensor-3"

    # Formatted alert
    $0 --severity critical --title "System Alert" --message "5 panels offline"

    # From JSON report
    $0 --from-json /tmp/panel-report.json

    # Custom webhook
    $0 --webhook https://hooks.slack.com/... --message "Test"

CONFIGURATION:
    Webhook URL is loaded from (in order):
    1. Command line --webhook flag
    2. Environment variable SLACK_WEBHOOK_URL
    3. File: $WEBHOOK_FILE

RATE LIMITING:
    By default, maximum 1 alert per topic per 5 minutes.
    Use --topic to separate different alert types, and
    --rate-limit-seconds to widen the window (86400 = once per day).

    The marker is stamped only after a SUCCESSFUL delivery, so a failed
    send does not consume the suppression window. Markers are stored in
    $RATE_LIMIT_DIR (persistent when /mnt/sensor-data exists, so a reboot
    cannot reset a daily window).

EXIT CODES:
    0   Success
    1   Configuration error
    2   Rate limited
    3   Delivery failed after retries
EOF
    exit 0
}

# Logging functions
log_info() { echo "[$(date +'%Y-%m-%d %H:%M:%S')] INFO: $*" >&2; }
log_error() { echo "[$(date +'%Y-%m-%d %H:%M:%S')] ERROR: $*" >&2; }

# Load webhook URL
load_webhook_url() {
    if [[ -n "$WEBHOOK_URL" ]]; then
        return 0  # Already set via command line
    elif [[ -n "${SLACK_WEBHOOK_URL:-}" ]]; then
        WEBHOOK_URL="$SLACK_WEBHOOK_URL"
        return 0
    elif [[ -f "$WEBHOOK_FILE" ]]; then
        WEBHOOK_URL=$(cat "$WEBHOOK_FILE")
        if [[ -z "$WEBHOOK_URL" ]]; then
            log_error "Webhook URL file is empty: $WEBHOOK_FILE"
            return 1
        fi
        return 0
    else
        log_error "Slack webhook URL not configured"
        log_error "Set SLACK_WEBHOOK_URL or create file: $WEBHOOK_FILE"
        return 1
    fi
}

# Check rate limit
check_rate_limit() {
    local topic=$1
    local bypass=${2:-false}
    
    if [[ "$bypass" == "true" ]]; then
        return 0
    fi
    
    mkdir -p "$RATE_LIMIT_DIR"
    local marker_file="$RATE_LIMIT_DIR/${topic}.last"
    
    if [[ -f "$marker_file" ]]; then
        local last_send=$(cat "$marker_file")
        local now=$(date +%s)
        local elapsed=$((now - last_send))
        
        if [[ $elapsed -lt $RATE_LIMIT_SECONDS ]]; then
            local remaining=$((RATE_LIMIT_SECONDS - elapsed))
            log_error "Rate limited: topic '$topic' (${remaining}s remaining)"
            return 1
        fi
    fi
    
    return 0
}

# Stamp the rate-limit marker. Called ONLY after a successful delivery so that
# a failed send does not silently consume the suppression window.
stamp_rate_limit() {
    local topic=$1
    local bypass=${2:-false}
    
    if [[ "$bypass" == "true" ]]; then
        return 0
    fi
    
    mkdir -p "$RATE_LIMIT_DIR"
    date +%s > "$RATE_LIMIT_DIR/${topic}.last"
}

# Escape a string for embedding in a JSON string literal.
#
# Callers use a literal two-character "\n" sequence to request a line break
# (the long-standing convention in this repo), so those are converted to real
# newlines first and then re-encoded by the JSON encoder. Quotes, backslashes
# and control characters are escaped so plant names or messages containing
# them cannot produce malformed JSON.
json_escape() {
    if command -v python3 > /dev/null 2>&1; then
        printf '%s' "$1" | python3 -c \
            'import json,sys; sys.stdout.write(json.dumps(sys.stdin.read().replace("\\n", "\n"))[1:-1])'
    else
        # Fallback: escape backslashes and quotes, then restore "\n" markers.
        printf '%s' "$1" \
            | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' \
            | sed -e 's/\\\\n/\\n/g'
    fi
}

# Build JSON payload
build_payload() {
    local severity=$1
    local title=$2
    local message=$3
    
    local color emoji timestamp
    color=$(severity_color "$severity")
    emoji=$(severity_emoji "$severity")
    timestamp=$(date +%s)
    
    # Escape so plant names / messages containing quotes or backslashes
    # cannot produce malformed JSON.
    title=$(json_escape "$title")
    message=$(json_escape "$message")
    
    cat <<EOF
{
  "username": "Soil Monitor Bot",
  "icon_emoji": ":seedling:",
  "attachments": [
    {
      "color": "$color",
      "title": "$emoji $title",
      "text": "$message",
      "footer": "Soil Moisture Monitoring System",
      "footer_icon": "https://platform.slack-edge.com/img/default_application_icon.png",
      "ts": $timestamp
    }
  ]
}
EOF
}

# Send to Slack with retry
send_to_slack() {
    local payload=$1
    local attempt=1
    local http_code response_file
    # A private file per run: two checks alerting at once must not read each
    # other's response.
    response_file=$(mktemp "${TMPDIR:-/tmp}/slack-response.XXXXXX") || return 1
    # shellcheck disable=SC2064
    trap "rm -f '$response_file'" EXIT
    
    while [[ $attempt -le $MAX_RETRIES ]]; do
        # "|| true": on a timeout curl exits non-zero and prints 000 as the
        # code; that is a failed attempt to retry, not a reason to abort.
        http_code=$(curl -s -o "$response_file" -w "%{http_code}" \
            --connect-timeout "$CONNECT_TIMEOUT" \
            --max-time "$MAX_TIME" \
            -X POST \
            -H 'Content-Type: application/json' \
            --data "$payload" \
            "$WEBHOOK_URL") || true
        
        if [[ "$http_code" == "200" ]]; then
            log_info "Slack notification sent successfully (attempt $attempt)"
            return 0
        else
            log_error "Slack delivery failed (attempt $attempt/$MAX_RETRIES, HTTP ${http_code:-none})"
            
            if [[ -s "$response_file" ]]; then
                cat "$response_file" >&2
                echo >&2
            fi
            
            if [[ $attempt -lt $MAX_RETRIES ]]; then
                local delay=$((RETRY_DELAY * attempt))
                log_info "Retrying in ${delay}s..."
                sleep "$delay"
            fi
        fi
        
        attempt=$((attempt + 1))
    done
    
    log_error "Failed to deliver Slack notification after $MAX_RETRIES attempts"
    return 1
}

# Parse command line arguments
BYPASS_RATE_LIMIT=false
DRY_RUN=false

while [[ $# -gt 0 ]]; do
    case $1 in
        --severity)
            SEVERITY="$2"
            shift 2
            ;;
        --title)
            TITLE="$2"
            shift 2
            ;;
        --message)
            MESSAGE="$2"
            shift 2
            ;;
        --topic)
            TOPIC="$2"
            shift 2
            ;;
        --webhook)
            WEBHOOK_URL="$2"
            shift 2
            ;;
        --from-json)
            FROM_JSON="$2"
            shift 2
            ;;
        --rate-limit-seconds)
            RATE_LIMIT_SECONDS="$2"
            shift 2
            ;;
        --no-rate-limit)
            BYPASS_RATE_LIMIT=true
            shift
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --help)
            usage
            ;;
        -*)
            log_error "Unknown option: $1"
            usage
            ;;
        *)
            # Positional argument - treat as simple message
            MESSAGE="$1"
            shift
            ;;
    esac
done

# Validate severity
if ! severity_color "$SEVERITY" > /dev/null; then
    log_error "Invalid severity: $SEVERITY (use: info, warning, critical, success)"
    exit 1
fi

# Load webhook URL
if ! load_webhook_url; then
    exit 1
fi

# Check rate limit
if ! check_rate_limit "$TOPIC" "$BYPASS_RATE_LIMIT"; then
    exit 2
fi

# Handle --from-json
if [[ -n "$FROM_JSON" ]]; then
    if [[ ! -f "$FROM_JSON" ]]; then
        log_error "JSON file not found: $FROM_JSON"
        exit 1
    fi
    
    # Extract summary from JSON report
    TITLE=$(jq -r '.summary.title // "Grafana Panel Health Report"' "$FROM_JSON")
    
    total=$(jq -r '.summary.total_panels // 0' "$FROM_JSON")
    healthy=$(jq -r '.summary.healthy // 0' "$FROM_JSON")
    no_data=$(jq -r '.summary.no_data // 0' "$FROM_JSON")
    errors=$(jq -r '.summary.query_error // 0' "$FROM_JSON")
    
    MESSAGE="Total Panels: $total\n"
    MESSAGE+="✓ Healthy: $healthy\n"
    MESSAGE+="✗ No Data: $no_data\n"
    MESSAGE+="⚠ Errors: $errors\n"
    
    if [[ $no_data -gt 0 ]] || [[ $errors -gt 0 ]]; then
        SEVERITY="warning"
        if [[ $no_data -gt 5 ]]; then
            SEVERITY="critical"
        fi
    else
        SEVERITY="success"
    fi
fi

# Ensure we have a message
if [[ -z "$MESSAGE" ]]; then
    log_error "No message provided"
    usage
fi

# Set default title if not provided
if [[ -z "$TITLE" ]]; then
    case $SEVERITY in
        info)
            TITLE="Information"
            ;;
        warning)
            TITLE="Warning"
            ;;
        critical)
            TITLE="Critical Alert"
            ;;
        success)
            TITLE="Success"
            ;;
    esac
fi

# Build payload
PAYLOAD=$(build_payload "$SEVERITY" "$TITLE" "$MESSAGE")

# Dry run: show what would be sent and stop (no marker stamped)
if [[ "$DRY_RUN" == "true" ]]; then
    log_info "DRY RUN - not sending. Payload:"
    printf '%s\n' "$PAYLOAD"
    exit 0
fi

# Send notification
if send_to_slack "$PAYLOAD"; then
    stamp_rate_limit "$TOPIC" "$BYPASS_RATE_LIMIT"
    exit 0
else
    exit 3
fi
