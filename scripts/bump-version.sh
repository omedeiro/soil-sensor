#!/bin/bash
#
# bump-version.sh
# Cut a release: bump the version and turn the changelog's [Unreleased] section
# into the new release.
#
# There are two version numbers, each written in exactly one place:
#
#   system     VERSION                    (repo root; the Pi scripts, dashboards, docs)
#   firmware   firmware/src/config.h      (FIRMWARE_VERSION; reported by every board
#                                          as fw_version in its heartbeat)
#
# Nothing else in the repo states a version, so nothing else needs editing.
# scripts/check-versions.sh (run in CI) checks that it stays that way.
#
# Usage:
#   ./scripts/bump-version.sh <major|minor|patch> [firmware|system|docs] [--dry-run]
#
#   system, docs   (default) bump VERSION only
#   firmware       bump VERSION and FIRMWARE_VERSION by the same step
#   --dry-run      print what would change, change nothing
#
# Examples:
#   ./scripts/bump-version.sh minor             # 2.14.0 -> 2.15.0
#   ./scripts/bump-version.sh minor firmware    # also firmware 2.5.0 -> 2.6.0
#
# Exit codes: 0 done, 1 could not bump (nothing was changed), 2 bad usage

set -euo pipefail

ROOT="${BUMP_VERSION_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
VERSION_FILE="$ROOT/VERSION"
CHANGELOG="$ROOT/docs/CHANGELOG.md"
CONFIG_H="$ROOT/firmware/src/config.h"

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }
die()   { echo "✗ $1" >&2; exit 1; }

STEP=""
TARGET="system"
DRY_RUN=false
for arg in "$@"; do
    case "$arg" in
        major|minor|patch)    [ -z "$STEP" ] || { usage >&2; exit 2; }; STEP=$arg ;;
        firmware|system|docs) TARGET=$arg ;;
        --dry-run)            DRY_RUN=true ;;
        -h|--help)            usage; exit 0 ;;
        *)                    echo "Unknown argument: $arg" >&2; usage >&2; exit 2 ;;
    esac
done
[ -n "$STEP" ] || { usage >&2; exit 2; }

SEMVER='^[0-9]+\.[0-9]+\.[0-9]+$'

bump() {    # bump VERSION STEP -> new version
    local major minor patch
    IFS=. read -r major minor patch <<< "$1"
    case "$2" in
        major) echo "$((major + 1)).0.0" ;;
        minor) echo "$major.$((minor + 1)).0" ;;
        patch) echo "$major.$minor.$((patch + 1))" ;;
    esac
}

# ── Read everything and check it before changing anything ────────────────────
[ -f "$VERSION_FILE" ] || die "$VERSION_FILE not found"
CURRENT=$(tr -d '[:space:]' < "$VERSION_FILE")
[[ "$CURRENT" =~ $SEMVER ]] || die "VERSION holds '$CURRENT', not MAJOR.MINOR.PATCH"
NEW=$(bump "$CURRENT" "$STEP")

[ -f "$CHANGELOG" ] || die "$CHANGELOG not found"
grep -q '^## \[Unreleased\]$' "$CHANGELOG" || die "docs/CHANGELOG.md has no '## [Unreleased]' heading"
grep -q "^## \[$NEW\]" "$CHANGELOG" && die "docs/CHANGELOG.md already has a [$NEW] entry"
# Is there anything under [Unreleased] to release? Entries and their headings
# count; the `---` rule between releases does not.
UNRELEASED_LINES=$(awk '/^## \[Unreleased\]$/ { on = 1; next } /^## \[/ { on = 0 } on && /^(- |\* |#)/' "$CHANGELOG" | wc -l)
[ "$UNRELEASED_LINES" -gt 0 ] || die "[Unreleased] in docs/CHANGELOG.md is empty: there is nothing to release"

FW_CURRENT=""
FW_NEW=""
if [ "$TARGET" = "firmware" ]; then
    [ -f "$CONFIG_H" ] || die "$CONFIG_H not found"
    FW_CURRENT=$(sed -n -E 's/^#define FIRMWARE_VERSION[[:space:]]+"([^"]+)".*/\1/p' "$CONFIG_H")
    [[ "$FW_CURRENT" =~ $SEMVER ]] || die "FIRMWARE_VERSION in config.h is '$FW_CURRENT', not MAJOR.MINOR.PATCH"
    FW_NEW=$(bump "$FW_CURRENT" "$STEP")
fi

TODAY=$(date +%Y-%m-%d)
echo "System:   $CURRENT -> $NEW"
[ -n "$FW_NEW" ] && echo "Firmware: $FW_CURRENT -> $FW_NEW"
echo "Changelog: $UNRELEASED_LINES line(s) under [Unreleased] become [$NEW] - $TODAY"

if [ "$DRY_RUN" = "true" ]; then
    echo "(dry run: nothing changed)"
    exit 0
fi

# ── Write ────────────────────────────────────────────────────────────────────
echo "$NEW" > "$VERSION_FILE"

# [Unreleased] stays as an empty heading; what was under it now sits under the
# new release heading.
TMP=$(mktemp)
awk -v new="$NEW" -v today="$TODAY" '
    /^## \[Unreleased\]$/ && !done {
        print; print ""; print "---"; print ""; print "## [" new "] - " today
        done = 1; next
    }
    { print }
' "$CHANGELOG" > "$TMP"
cat "$TMP" > "$CHANGELOG"
rm -f "$TMP"

if [ -n "$FW_NEW" ]; then
    TMP=$(mktemp)
    sed -E "s/^(#define FIRMWARE_VERSION[[:space:]]+)\"[^\"]+\"/\1\"$FW_NEW\"/" "$CONFIG_H" > "$TMP"
    cat "$TMP" > "$CONFIG_H"
    rm -f "$TMP"
fi

echo ""
echo "✓ Bumped to $NEW"
echo "Next:"
echo "  1. Review: git diff"
echo "  2. Commit on a branch and open a PR: chore: release v$NEW"
echo "  3. After it merges: git tag -a v$NEW -m 'Release v$NEW' && git push origin v$NEW"
[ -n "$FW_NEW" ] && echo "  4. Flash the fleet: cd firmware && ./flash-fleet.sh"
exit 0
