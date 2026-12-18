#!/usr/bin/env bash
# test-flash-fleet.sh — offline tests for firmware/flash-fleet.sh.
#
# Runs the real script with every outside command replaced by a stub on PATH
# (pio, ping, arp, ssh, strings, nm, sleep), so it needs no boards, no Pi and no
# PlatformIO. What is under test is the script's decisions: which board it is
# willing to flash, and what it accepts as proof that a flash worked.
#
#   ./tests/test-flash-fleet.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/firmware/flash-fleet.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

BUILD="2.5.0+abc1234"
PASSED=0; FAILED=0

# ── Stubs ────────────────────────────────────────────────────────────────────
mkdir -p "$WORK/bin"

# pio: record every call; a build "produces" an ELF carrying the identity flags.
cat > "$WORK/bin/pio" <<'STUB'
#!/usr/bin/env bash
echo "pio $*" >> "$STUB_LOG"
case " $* " in *" upload "*) exit "${STUB_UPLOAD_RC:-0}";; esac
env_name=""; prev=""
for a in "$@"; do [ "$prev" = "-e" ] && env_name="$a"; prev="$a"; done
mkdir -p ".pio/build/$env_name"
id="$(printf '%s' "$PLATFORMIO_BUILD_FLAGS" | sed -n 's/.*DEVICE_ID=[\\"]*\([a-z0-9-]*\).*/\1/p')"
loc="$(printf '%s' "$PLATFORMIO_BUILD_FLAGS" | sed -n 's/.*DEVICE_LOCATION=[\\"]*\([a-z-]*\).*/\1/p')"
typ="$(printf '%s' "$PLATFORMIO_BUILD_FLAGS" | sed -n 's/.*DEVICE_TYPE=\([01]\).*/\1/p')"
printf '%s\n%s\n%s\ntype=%s\n' "$id" "$loc" "$STUB_BUILD" "$typ" > ".pio/build/$env_name/firmware.elf"
STUB

# strings/nm: the "ELF" is a text file, so read it as one.
cat > "$WORK/bin/strings" <<'STUB'
#!/usr/bin/env bash
cat "$1"
STUB
cat > "$WORK/bin/nm" <<'STUB'
#!/usr/bin/env bash
grep -q '^type=1$' "$1" && echo "00000000 T _ZN3DHT4readEb"
exit 0
STUB

cat > "$WORK/bin/ping" <<'STUB'
#!/usr/bin/env bash
exit "${STUB_PING_RC:-0}"
STUB

# arp: answer in macOS format, MAC taken from STUB_ARP ("ip=mac ip=mac").
cat > "$WORK/bin/arp" <<'STUB'
#!/usr/bin/env bash
ip="${!#}"
for pair in $STUB_ARP; do
  if [ "${pair%%=*}" = "$ip" ]; then echo "? ($ip) at ${pair#*=} on en0 ifscope [ethernet]"; exit 0; fi
done
echo "? ($ip) at (incomplete) on en0 ifscope [ethernet]"
STUB
cat > "$WORK/bin/ip" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB

# ssh: the Pi. A grep is the token read; a curl is the heartbeat query, which
# answers with whatever build STUB_REPORTS names ("" = no heartbeat since the flash).
cat > "$WORK/bin/ssh" <<'STUB'
#!/usr/bin/env bash
echo "ssh ${*: -1}" >> "$STUB_LOG"
case "${*: -1}" in
  grep*) [ -n "${STUB_NO_TOKEN:-}" ] || echo "read-token" ;;
  curl*)
    printf '#datatype,string,long,dateTime:RFC3339,string\r\n#group,false,false,false,false\r\n#default,_result,,,\r\n'
    printf ',result,table,_value,_time\r\n'
    [ -z "$STUB_REPORTS" ] || printf ',,0,%s,2026-12-18T03:30:00Z\r\n' "$STUB_REPORTS"
    ;;
esac
STUB

cat > "$WORK/bin/sleep" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$WORK"/bin/*

# ── Harness ──────────────────────────────────────────────────────────────────
MAC7="$(jq -r '.sensors[] | select(.id=="sensor-7") | .mac' "$REPO_ROOT/sensors-config.json")"
IP7="$(jq -r '.sensors[] | select(.id=="sensor-7") | .ip' "$REPO_ROOT/sensors-config.json")"
IP8="$(jq -r '.climate_sensors[] | select(.id=="sensor-8") | .ip' "$REPO_ROOT/sensors-config.json")"
MAC8="$(jq -r '.climate_sensors[] | select(.id=="sensor-8") | .mac' "$REPO_ROOT/sensors-config.json")"
# Every device answering from its own address with its own MAC.
ALL_ARP="$(jq -r '(.sensors + .climate_sensors)[] | "\(.ip)=\(.mac)"' "$REPO_ROOT/sensors-config.json" | tr '\n' ' ')"

# run <stdin> <args...>; the scenario sets STUB_* first. Output lands in $OUT, exit code in $RC.
run() {
  local input="$1"; shift
  : > "$WORK/calls.log"
  OUT="$(printf '%s' "$input" | env PATH="$WORK/bin:$PATH" \
      STUB_LOG="$WORK/calls.log" STUB_BUILD="$BUILD" \
      STUB_ARP="${STUB_ARP:-}" STUB_REPORTS="${STUB_REPORTS:-}" \
      STUB_UPLOAD_RC="${STUB_UPLOAD_RC:-0}" STUB_PING_RC="${STUB_PING_RC:-0}" \
      STUB_NO_TOKEN="${STUB_NO_TOKEN:-}" \
      OTA_PASSWORD=test-only VERIFY_TIMEOUT=30 VERIFY_POLL=10 \
      "$SCRIPT" "$@" 2>&1)"
  RC=$?
  UPLOADS="$(grep -c ' upload ' "$WORK/calls.log" || true)"
  BUILDS="$(grep -c '^pio run' "$WORK/calls.log" || true)"
}

reset() { STUB_ARP="$ALL_ARP"; STUB_REPORTS="$BUILD"; STUB_UPLOAD_RC=0; STUB_PING_RC=0; STUB_NO_TOKEN=""; }

check() {  # check <description> <condition...>
  local what="$1"; shift
  if "$@"; then
    PASSED=$((PASSED + 1)); echo "  ✓ $what"
  else
    FAILED=$((FAILED + 1)); echo "  ✗ $what"
    echo "    rc=$RC uploads=$UPLOADS builds=$BUILDS"; printf '%s\n' "$OUT" | sed 's/^/    | /'
  fi
}
says()    { grep -qF -- "$1" <<< "$OUT"; }
rc_is()   { [ "$RC" -eq "$1" ]; }
uploads() { [ "$UPLOADS" -eq "$1" ]; }

echo "flash-fleet.sh"

echo "single device, everything healthy"
reset; run "" --only sensor-7
check "exits 0"                                  rc_is 0
check "confirms the board's MAC before flashing" says "identity confirmed: $IP7 is $MAC7"
check "uploads once"                             uploads 1
check "confirms the new build from a heartbeat"  says "confirmed after"
check "targets the OTA environment"              grep -q -- '-e esp8266-ota --target upload --upload-port '"$IP7" "$WORK/calls.log"

echo "the address now belongs to a different board"
reset; STUB_ARP="$IP7=$MAC8"; run "" --only sensor-7
check "exits 1"                                  rc_is 1
check "says whose address it is"                 says "ABORT: $IP7 is $MAC8, but sensor-7 is $MAC7"
check "builds and uploads nothing"               [ "$BUILDS" -eq 0 ]

echo "macOS arp drops leading zeros"
reset; STUB_ARP="$IP7=$(printf '%s' "$MAC7" | sed 's/^0//; s/:0/:/g')"; run "" --only sensor-7
check "still matches"                            rc_is 0

echo "the MAC cannot be read"
reset; STUB_ARP=""; run "" --only sensor-7
check "refuses to flash"                         rc_is 1
check "explains why"                             says "cannot read the MAC of $IP7"
check "uploads nothing"                          uploads 0
reset; STUB_ARP=""; run "" --only sensor-7 --no-mac-check
check "--no-mac-check overrides"                 rc_is 0

echo "board does not answer ping"
reset; STUB_PING_RC=1; run "" --only sensor-7
check "is skipped and counted as failed"         rc_is 1
check "uploads nothing"                          uploads 0

echo "upload succeeds but the board never reports the new build"
reset; STUB_REPORTS=""; run "" --only sensor-7
check "exits 1"                                  rc_is 1
check "says it was not confirmed"                says "NOT CONFIRMED"
reset; STUB_REPORTS="2.4.9+0ldbu1d"; run "" --only sensor-7
check "an old build's heartbeat is not proof"    rc_is 1
check "names the build it saw instead"           says "reports 2.4.9+0ldbu1d"

echo "the InfluxDB token cannot be read"
reset; STUB_NO_TOKEN=1; run "" --only sensor-7
check "stops before touching a board"            rc_is 1
check "uploads nothing"                          uploads 0

echo "climate board"
reset; run "" --only sensor-8
check "builds with DEVICE_TYPE=1 and passes the DHT check" says "identity verified in binary: sensor-8 / living-room / climate"
check "exits 0"                                  rc_is 0

echo "fleet run: canary fails"
reset; STUB_REPORTS=""; run "y" 
check "exits 1"                                  rc_is 1
check "flashes only the canary"                  uploads 1
check "says the rest were not touched"           says "No other board was touched"

echo "fleet run: canary passes, operator declines"
reset; run "n"
check "stops after the canary"                   uploads 1
check "exits 0"                                  rc_is 0

echo "fleet run: all healthy"
reset; run "y"
check "flashes all nine"                         uploads 9
check "exits 0"                                  rc_is 0

echo "fleet run: a later board is at the wrong address"
reset; STUB_ARP="$(printf '%s' "$ALL_ARP" | sed "s/$IP8=$MAC8/$IP8=$MAC7/")"; run "y"
check "exits 1"                                  rc_is 1
check "stops at the first failure"               says "Stopping: sensor-8 failed"
check "does not flash the boards after it"       [ "$UPLOADS" -lt 9 ]
reset; STUB_ARP="$(printf '%s' "$ALL_ARP" | sed "s/$IP8=$MAC8/$IP8=$MAC7/")"; run "y" --keep-going
check "--keep-going flashes the other eight"     uploads 8

echo "dry run"
reset; STUB_NO_TOKEN=1; run "" --dry-run
check "exits 0 without a token"                  rc_is 0
check "builds nothing"                           [ "$BUILDS" -eq 0 ]
check "still identifies every board"             [ "$(printf '%s' "$OUT" | grep -c 'identity confirmed')" -eq 9 ]

echo "USB"
reset; STUB_ARP=""; run "" --only sensor-7 --usb /dev/ttyUSB0
check "needs no MAC check"                       rc_is 0
check "uses the USB environment and port"        grep -q -- '-e esp8266 --target upload --upload-port /dev/ttyUSB0' "$WORK/calls.log"
reset; run "" --usb /dev/ttyUSB0
check "requires --only"                          rc_is 2

rm -rf "$REPO_ROOT/firmware/.pio/build/esp8266-ota/firmware.elf" "$REPO_ROOT/firmware/.pio/build/esp8266/firmware.elf" 2>/dev/null
rmdir -p "$REPO_ROOT/firmware/.pio/build/esp8266-ota" "$REPO_ROOT/firmware/.pio/build/esp8266" 2>/dev/null

echo
echo "Passed: $PASSED   Failed: $FAILED"
[ "$FAILED" -eq 0 ]
