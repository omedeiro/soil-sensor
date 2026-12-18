#!/bin/bash
#
# check-versions.sh
# The system version lives in VERSION and the firmware version in
# firmware/src/config.h. This fails when either is malformed, when the
# changelog disagrees with VERSION, or when a doc states a version of its own
# again (the README title said v2.12.1 while the changelog was at 2.14.0).
#
# Usage: ./scripts/check-versions.sh
# Exit codes: 0 consistent, 1 a check failed

set -uo pipefail

ROOT="${CHECK_VERSIONS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SEMVER='^[0-9]+\.[0-9]+\.[0-9]+$'
FAILED=0
bad() { echo "✗ $1"; FAILED=1; }

VERSION=$(tr -d '[:space:]' < "$ROOT/VERSION" 2>/dev/null)
if [[ "$VERSION" =~ $SEMVER ]]; then
    echo "  system version:   $VERSION (VERSION)"
else
    bad "VERSION holds '${VERSION:-nothing}', not MAJOR.MINOR.PATCH"
fi

# The newest release in the changelog is the first heading after [Unreleased].
RELEASED=$(sed -n -E 's/^## \[([0-9]+\.[0-9]+\.[0-9]+)\].*/\1/p' "$ROOT/docs/CHANGELOG.md" | head -1)
if [ "$RELEASED" != "$VERSION" ]; then
    bad "VERSION is $VERSION but the newest release in docs/CHANGELOG.md is ${RELEASED:-missing} (use scripts/bump-version.sh)"
fi
grep -q '^## \[Unreleased\]$' "$ROOT/docs/CHANGELOG.md" \
    || bad "docs/CHANGELOG.md has no '## [Unreleased]' heading for new entries"

FIRMWARE=$(sed -n -E 's/^#define FIRMWARE_VERSION[[:space:]]+"([^"]+)".*/\1/p' "$ROOT/firmware/src/config.h")
if [[ "$FIRMWARE" =~ $SEMVER ]]; then
    echo "  firmware version: $FIRMWARE (firmware/src/config.h)"
else
    bad "FIRMWARE_VERSION in firmware/src/config.h is '${FIRMWARE:-missing}', not MAJOR.MINOR.PATCH"
fi

# Headings that used to carry their own copy of a version.
while IFS=: read -r file pattern; do
    [ -f "$ROOT/$file" ] || continue
    hit=$(grep -n -E "$pattern" "$ROOT/$file" | head -1)
    [ -z "$hit" ] || bad "$file states a version of its own (line ${hit%%:*}); VERSION and config.h are the only places"
done <<'EOF'
README.md:^# .*v[0-9]+\.[0-9]+\.[0-9]+
README.md:^### (ESP8266 Firmware|Raspberry Pi Server) \(v[0-9]
grafana-dashboards/README.md:Monitoring System \(v[0-9]
EOF

[ "$FAILED" -eq 0 ] && echo "  versions are consistent"
exit "$FAILED"
