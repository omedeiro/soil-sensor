#!/bin/bash
# shellcheck disable=SC2016,SC2034  # conditions are eval-ed by expect(); OUT/RC are read there
#
# test-check-doc-links.sh
# Proves scripts/check-doc-links.py catches what it claims to and leaves
# working links alone, on a small tree of Markdown files in a temp directory.
#
# Usage: ./tests/test-check-doc-links.sh
# Exit codes: 0 all checks pass, 1 a check failed

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECKER="$REPO_ROOT/scripts/check-doc-links.py"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/docs/guides"

PASSED=0
FAILED=0
ok()  { PASSED=$((PASSED + 1)); }
bad() { FAILED=$((FAILED + 1)); echo "✗ $1"; printf '%s\n' "${OUT:-}" | tail -8 | sed 's/^/      /'; }
expect() { if eval "$2"; then ok; else bad "$1"; fi; }   # expect NAME CONDITION

cat > "$WORK/docs/guides/SETUP.md" <<'DOC'
# Setup

## 2. 🔍 Sensor Explorer (`sensor-explorer.json`)

## Install

## Install
DOC
touch "$WORK/diagram.png"

run() {         # run MARKDOWN -> writes it as README.md and checks it; sets OUT and RC
    printf '%s\n' "$1" > "$WORK/README.md"
    OUT=$(python3 "$CHECKER" --root "$WORK" "$WORK/README.md" 2>&1)
    RC=$?
}

echo "check-doc-links: links that work"
run '[setup](docs/guides/SETUP.md) and ![diagram](diagram.png) and [dir](docs/guides)'
expect "files, images and directories that exist" '[ "$RC" -eq 0 ]'
run '[install](docs/guides/SETUP.md#install) [second](docs/guides/SETUP.md#install-1)'
expect "a heading, and a repeated heading by its -1 suffix" '[ "$RC" -eq 0 ]'
run '[explorer](docs/guides/SETUP.md#2--sensor-explorer-sensor-explorerjson)'
expect "a heading with an emoji and inline code, as GitHub slugs it" '[ "$RC" -eq 0 ]'
run '[site](https://example.com/nothing) [mail](mailto:someone@example.com)'
expect "external links are not checked" '[ "$RC" -eq 0 ]'
run '[root](/docs/guides/SETUP.md)'
expect "a leading slash means the repository root" '[ "$RC" -eq 0 ]'
run '# Top

[here](#top)'
expect "an anchor in the same file" '[ "$RC" -eq 0 ]'
run 'Write it as `[text](missing.md)`.

```
[example](also-missing.md)
```'
expect "links inside code are ignored" '[ "$RC" -eq 0 ]'

echo "check-doc-links: links that do not"
run '[gone](docs/MISSING.md)'
expect "a file that does not exist" '[ "$RC" -eq 1 ] && grep -q "README.md:1: docs/MISSING.md -> no such file" <<< "$OUT"'
run '[moved](SETUP.md)'
expect "a file that exists somewhere else" '[ "$RC" -eq 1 ]'
run '[anchor](docs/guides/SETUP.md#uninstall)'
expect "a heading that does not exist" '[ "$RC" -eq 1 ] && grep -q "no heading" <<< "$OUT"'
run 'fine

[one](a.md) [two](b.md)'
expect "every broken link is listed, with its line" '[ "$RC" -eq 1 ] && [ "$(grep -c "README.md:3:" <<< "$OUT")" -eq 2 ]'

OUT=$("$CHECKER" 2>&1); RC=$?
expect "this repository has no broken links" '[ "$RC" -eq 0 ]'

echo ""
echo "check-doc-links: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
