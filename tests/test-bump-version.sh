#!/bin/bash
# shellcheck disable=SC2016,SC2034  # conditions are eval-ed by expect(); OUT/RC are read there
#
# test-bump-version.sh
# Runs the real scripts/bump-version.sh and scripts/check-versions.sh against a
# small copy of the files they touch, in a temp directory.
#
# Usage: ./tests/test-bump-version.sh
# Exit codes: 0 all checks pass, 1 a check failed

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUMP="$REPO_ROOT/scripts/bump-version.sh"
CHECK="$REPO_ROOT/scripts/check-versions.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASSED=0
FAILED=0
ok()  { PASSED=$((PASSED + 1)); }
bad() { FAILED=$((FAILED + 1)); echo "✗ $1"; printf '%s\n' "${OUT:-}" | tail -8 | sed 's/^/      /'; }
expect() { if eval "$2"; then ok; else bad "$1"; fi; }   # expect NAME CONDITION

fresh() {       # a tree at system 2.14.0, firmware 2.5.0, with unreleased entries
    rm -rf "$WORK/tree"
    mkdir -p "$WORK/tree/docs" "$WORK/tree/firmware/src" "$WORK/tree/grafana-dashboards"
    echo "2.14.0" > "$WORK/tree/VERSION"
    cat > "$WORK/tree/docs/CHANGELOG.md" <<'CHANGELOG'
# Changelog

---

## [Unreleased]

### Changed
- **Something new** that has not been released

---

## [2.14.0] - 2026-08-23

### Fixed
- An older entry
CHANGELOG
    cat > "$WORK/tree/firmware/src/config.h" <<'CONFIG'
// ─── Version ───
#define FIRMWARE_VERSION    "2.5.0"
#define FIRMWARE_VERSION_FULL  FIRMWARE_VERSION "+" FIRMWARE_BUILD
CONFIG
    echo "# Soil Moisture Monitoring System" > "$WORK/tree/README.md"
    echo "8 dashboards for the Soil Moisture Monitoring System." > "$WORK/tree/grafana-dashboards/README.md"
}
bump()  { OUT=$(BUMP_VERSION_ROOT="$WORK/tree" "$BUMP" "$@" 2>&1); RC=$?; }
check() { OUT=$(CHECK_VERSIONS_ROOT="$WORK/tree" "$CHECK" 2>&1); RC=$?; }
tree_hash() { (cd "$WORK/tree" && find . -type f -exec sha256sum {} + | sort | sha256sum); }

echo "bump-version: system release"
fresh
check
expect "the starting tree is consistent" '[ "$RC" -eq 0 ]'
bump minor
expect "exits 0" '[ "$RC" -eq 0 ]'
expect "VERSION is bumped" '[ "$(cat "$WORK/tree/VERSION")" = "2.15.0" ]'
expect "the changelog gets the release heading with today's date" 'grep -q "^## \[2.15.0\] - $(date +%Y-%m-%d)$" "$WORK/tree/docs/CHANGELOG.md"'
expect "the unreleased entry now sits under the new release" \
    '[ "$(awk "/^## \[2.15.0\]/ {on=1; next} /^## \[/ {on=0} on && /Something new/" "$WORK/tree/docs/CHANGELOG.md" | wc -l)" -eq 1 ]'
expect "[Unreleased] stays, empty, above it" \
    '[ "$(grep -n "^## \[" "$WORK/tree/docs/CHANGELOG.md" | head -2 | cut -d: -f2 | tr "\n" " ")" = "## [Unreleased] ## [2.15.0] - $(date +%Y-%m-%d) " ]'
expect "older releases are untouched" 'grep -q "^## \[2.14.0\] - 2026-08-23$" "$WORK/tree/docs/CHANGELOG.md" && grep -q "An older entry" "$WORK/tree/docs/CHANGELOG.md"'
expect "the firmware version is left alone" 'grep -q "FIRMWARE_VERSION    \"2.5.0\"" "$WORK/tree/firmware/src/config.h"'
check
expect "the result passes check-versions" '[ "$RC" -eq 0 ]'
bump patch
expect "a second bump with nothing unreleased refuses" '[ "$RC" -eq 1 ] && grep -q "nothing to release" <<< "$OUT" && [ "$(cat "$WORK/tree/VERSION")" = "2.15.0" ]'

echo "bump-version: firmware release"
fresh
bump patch firmware
expect "bumps both" '[ "$RC" -eq 0 ] && [ "$(cat "$WORK/tree/VERSION")" = "2.14.1" ] && grep -q "^#define FIRMWARE_VERSION    \"2.5.1\"$" "$WORK/tree/firmware/src/config.h"'
expect "leaves the line below it alone" 'grep -q "^#define FIRMWARE_VERSION_FULL  FIRMWARE_VERSION \"+\" FIRMWARE_BUILD$" "$WORK/tree/firmware/src/config.h"'
fresh
bump major
expect "major resets minor and patch" '[ "$(cat "$WORK/tree/VERSION")" = "3.0.0" ]'

echo "bump-version: changes nothing when it should not"
fresh
before=$(tree_hash)
bump minor --dry-run
expect "--dry-run prints the plan" '[ "$RC" -eq 0 ] && grep -q "2.14.0 -> 2.15.0" <<< "$OUT"'
expect "--dry-run changes nothing" '[ "$(tree_hash)" = "$before" ]'
bump sideways
expect "an unknown argument is a usage error" '[ "$RC" -eq 2 ] && [ "$(tree_hash)" = "$before" ]'
bump
expect "no argument is a usage error" '[ "$RC" -eq 2 ]'
echo "2.14" > "$WORK/tree/VERSION"
before=$(tree_hash)
bump minor
expect "a malformed VERSION stops it" '[ "$RC" -eq 1 ] && [ "$(tree_hash)" = "$before" ]'
fresh
sed -i 's/^## \[Unreleased\]$/## Unreleased/' "$WORK/tree/docs/CHANGELOG.md"
before=$(tree_hash)
bump minor
expect "a changelog with no [Unreleased] heading stops it" '[ "$RC" -eq 1 ] && [ "$(tree_hash)" = "$before" ]'
fresh
sed -i 's/"2.5.0"/"2.5"/' "$WORK/tree/firmware/src/config.h"
before=$(tree_hash)
bump minor firmware
expect "a malformed firmware version stops a firmware bump before VERSION is written" '[ "$RC" -eq 1 ] && [ "$(tree_hash)" = "$before" ]'

echo "check-versions: what it catches"
fresh
echo "2.13.0" > "$WORK/tree/VERSION"
check
expect "VERSION behind the changelog" '[ "$RC" -eq 1 ] && grep -q "newest release in docs/CHANGELOG.md is 2.14.0" <<< "$OUT"'
fresh
echo "# Soil Moisture Monitoring System — v2.12.1" > "$WORK/tree/README.md"
check
expect "a version in the README title" '[ "$RC" -eq 1 ] && grep -q "README.md states a version" <<< "$OUT"'
fresh
echo "### ESP8266 Firmware (v2.3.0)" >> "$WORK/tree/README.md"
check
expect "a version in a README section heading" '[ "$RC" -eq 1 ]'
fresh
echo "8 dashboards for the Soil Moisture Monitoring System (v2.11.2)." > "$WORK/tree/grafana-dashboards/README.md"
check
expect "a version in the dashboards README" '[ "$RC" -eq 1 ] && grep -q "grafana-dashboards/README.md" <<< "$OUT"'
fresh
sed -i 's/"2.5.0"/"two"/' "$WORK/tree/firmware/src/config.h"
check
expect "a malformed firmware version" '[ "$RC" -eq 1 ] && grep -q "FIRMWARE_VERSION" <<< "$OUT"'
OUT=$("$CHECK" 2>&1); RC=$?
expect "this repository passes" '[ "$RC" -eq 0 ]'

echo ""
echo "bump-version: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
