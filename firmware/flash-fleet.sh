#!/usr/bin/env bash
# flash-fleet.sh — the one way to flash a sensor, over the air or over USB.
#
# Replaces flash-ota-canary.sh (and the four other flash scripts that used to
# sit beside it, all since removed), which had four defects that made it
# unusable or actively destructive:
#
#   1. It built ONE binary and flashed it to every sensor, while DEVICE_ID is a
#      per-sensor #define in config.h. Every sensor would have been stamped with
#      the same id, collapsing per-plant history. This script rebuilds per sensor
#      and passes identity via -D (config.h now #ifndef-guards those defines, so
#      the flag actually wins — without the guard the header silently overrides it).
#   2. It ran `pio run --target upload` with no -e, so it did not select the
#      espota environment. This script uses -e esp8266-ota explicitly.
#   3. It read only .sensors[] from sensors-config.json, so the two climate units
#      (sensor-8, sensor-9) were never flashed. This script reads both arrays.
#   4. It used `declare -A`, which macOS's bash 3.2 does not support, so it could
#      not run on the machine it ships to. No associative arrays here.
#
# Two checks guard every flash:
#
#   BEFORE: the board at the target address must have the MAC that
#     sensors-config.json records for that device. The fleet is on DHCP, so a
#     stored IP can end up on a different board; flashing sensor-3's identity
#     onto it would merge two plants' histories. Boards are found by their mDNS
#     name (<device-id>.local) first, then by the last known IP in the config.
#   AFTER: the board must send a heartbeat, newer than the flash, whose
#     fw_version is the build that was just uploaded. "It pings" is not success
#     (a hung board pings), and neither is "it wrote recently" (the old
#     firmware's last heartbeat is seconds old when the upload starts).
#
# The first failure stops the run, so a bad build reaches one board, not nine.
#
# Usage:
#   ./flash-fleet.sh                   # canary first, confirm, then the rest
#   ./flash-fleet.sh --only sensor-3   # single device
#   ./flash-fleet.sh --dry-run         # locate and identify every board, build nothing
#   ./flash-fleet.sh --only sensor-3 --usb /dev/cu.usbserial-0001
#                                      # over USB, for a board OTA cannot reach
#   ./flash-fleet.sh --keep-going      # after the canary, do not stop at a failure
#   ./flash-fleet.sh --no-mac-check    # only if this machine cannot see the boards'
#                                      # MACs (different subnet); you vouch for the IPs
#
# Environment: PI_HOST (default 10.128.198.28), VERIFY_TIMEOUT (seconds, default 240).

set -uo pipefail
cd "$(dirname "$0")" || exit 1

CONFIG=../sensors-config.json
CANARY=sensor-7
PI="omedeiro@${PI_HOST:-10.128.198.28}"
ENVNAME=esp8266-ota
# A board heartbeats 60s after it boots; allow for the reboot, WiFi join and one
# missed beat before calling the flash a failure.
VERIFY_TIMEOUT="${VERIFY_TIMEOUT:-240}"
VERIFY_POLL="${VERIFY_POLL:-10}"
ONLY=""; DRYRUN=0; USB_PORT=""; KEEP_GOING=0; MAC_CHECK=1

while [ $# -gt 0 ]; do
  case "$1" in
    --only) ONLY="${2:-}"; shift 2;;
    --usb) USB_PORT="${2:-}"; shift 2;;
    --dry-run) DRYRUN=1; shift;;
    --keep-going) KEEP_GOING=1; shift;;
    --no-mac-check) MAC_CHECK=0; shift;;
    *) echo "unknown arg: $1"; exit 2;;
  esac
done

if [ -n "$USB_PORT" ]; then
  [ -n "$ONLY" ] || { echo "--usb flashes the one board on that cable: add --only <device-id>"; exit 2; }
  ENVNAME=esp8266
fi

command -v jq  >/dev/null || { echo "jq is required"; exit 1; }
command -v pio >/dev/null || { echo "platformio (pio) is required"; exit 1; }
[ -f "$CONFIG" ] || { echo "not found: $CONFIG"; exit 1; }

# OTA password comes from secrets.h (gitignored), never from platformio.ini.
OTA_PASSWORD="${OTA_PASSWORD:-$(sed -n 's/.*#define[[:space:]]*OTA_PASSWORD[[:space:]]*"\(.*\)".*/\1/p' src/secrets.h 2>/dev/null | head -1)}"
[ -n "$OTA_PASSWORD" ] || { echo "OTA_PASSWORD not found in src/secrets.h and not in the environment"; exit 1; }
export OTA_PASSWORD

# During a password rotation the board is still RUNNING the old password, so the
# upload must authenticate with that while the new one is compiled in. Set
# OTA_AUTH_PASSWORD=<old> for the rotation pass; afterwards leave it unset and it
# tracks OTA_PASSWORD.
OTA_AUTH_PASSWORD="${OTA_AUTH_PASSWORD:-$OTA_PASSWORD}"
export OTA_AUTH_PASSWORD
if [ "$OTA_AUTH_PASSWORD" != "$OTA_PASSWORD" ]; then
  echo "NOTE: rotating OTA password — authenticating with the old one, compiling in the new one."
fi

# id<TAB>location<TAB>ip<TAB>type<TAB>mac for soil probes AND climate units.
# Type is derived from WHICH array the device is in: .sensors[] are soil probes,
# .climate_sensors[] are DHT boards. Getting this wrong compiles out the wrong
# sensor path and the board reports nothing. "-" stands for a missing ip or mac:
# read splits on tabs and would otherwise swallow an empty column.
DEVICES="$(jq -r '(.sensors[] | [.id,.location,(.ip // "-"),"soil",(.mac // "-")]), ((.climate_sensors // [])[] | [.id,.location,(.ip // "-"),"climate",(.mac // "-")]) | @tsv' "$CONFIG" | sort)"
[ -n "$DEVICES" ] || { echo "no devices in $CONFIG"; exit 1; }

echo "=== Fleet ==="
printf '%s\n' "$DEVICES" | while IFS=$'\t' read -r id loc ip typ mac; do printf "  %-10s %-13s %-16s %-8s %s\n" "$id" "$loc" "$ip" "$typ" "$mac"; done
echo "  total: $(printf '%s\n' "$DEVICES" | wc -l | tr -d ' ')"
echo

# Lower-case and zero-pad a MAC. macOS `arp` prints "0:1c:b3:..." for 00:1c:b3:...
norm_mac() {
  printf '%s\n' "$1" | tr 'A-F-' 'a-f:' | awk -F: 'NF==6 {
    out = ""
    for (i = 1; i <= 6; i++) { o = $i; if (length(o) == 1) o = "0" o; out = out (i > 1 ? ":" : "") o }
    print out
  }'
}

# The MAC this machine's ARP table holds for an IP (the ping just before the call
# puts it there). Empty when it cannot be seen, e.g. the board is behind a router.
mac_of_ip() {
  local raw
  raw="$( { arp -n "$1" 2>/dev/null; ip neigh show "$1" 2>/dev/null; } \
          | grep -Eio '([0-9a-f]{1,2}[:-]){5}[0-9a-f]{1,2}' | head -1)"
  if [ -n "$raw" ]; then norm_mac "$raw"; fi
}

# Where a device is now. Each board advertises <device-id>.local over mDNS
# (ArduinoOTA.setHostname), which follows it across DHCP leases; the ip in
# sensors-config.json is only the last lease someone wrote down.
resolve_ip() {
  local id="$1" fallback="$2" found
  found="$(python3 -c '
import socket, sys
try:
    print(socket.gethostbyname(sys.argv[1] + ".local"))
except Exception:
    pass
' "$id" 2>/dev/null)"
  printf '%s\n' "${found:-$fallback}"
}

# Read token lives on the Pi. The firmware's token is WRITE-ONLY and cannot be
# used to verify anything, so read back through the Pi instead.
read_token() {
  ssh -o BatchMode=yes -o ConnectTimeout=8 "$PI" \
    'grep -m1 "^INFLUX_TOKEN=" /mnt/sensor-data/config/panel-health.env | cut -d= -f2- | tr -d "\"'"'"'"' 2>/dev/null
}

# The fw_version in the newest heartbeat this device has written at or after
# $3 (unix seconds). Empty when it has written none, or when what it is running
# predates fw_version (firmware before 2.5.0).
build_reported_since() {
  local id="$1" tok="$2" since="$3"
  ssh -o BatchMode=yes -o ConnectTimeout=10 "$PI" "curl -s --max-time 20 -X POST \
    'http://localhost:8086/api/v2/query?org=soil-monitoring' \
    -H 'Authorization: Token $tok' -H 'Content-Type: application/vnd.flux' \
    -H 'Accept: application/csv' \
    -d 'from(bucket:\"sensor-readings\") |> range(start: $since) |> filter(fn:(r)=> r._measurement==\"sensor_heartbeat\" and r.device_id==\"$id\" and r._field==\"fw_version\") |> group() |> sort(columns:[\"_time\"]) |> last() |> keep(columns:[\"_time\",\"_value\"])'" 2>/dev/null \
    | python3 -c '
import csv, sys
rows = [r for r in csv.reader(line for line in sys.stdin.read().replace("\r", "").splitlines()
                              if line and not line.startswith("#"))]
# Find the column by name: InfluxDB does not promise an order.
value = ""
header = None
for row in rows:
    if "_value" in row:
        header = row
    elif header and len(row) == len(header):
        value = row[header.index("_value")]
print(value)
'
}

# Block until the device reports the build just uploaded, or time out.
confirm_running() {
  local id="$1" expected="$2" since="$3" waited=0 reported=""
  echo -n "  waiting for a heartbeat from $expected"
  while [ "$waited" -lt "$VERIFY_TIMEOUT" ]; do
    sleep "$VERIFY_POLL"; waited=$((waited + VERIFY_POLL))
    reported="$(build_reported_since "$id" "$TOK" "$since")"
    if [ "$reported" = "$expected" ]; then
      echo " — confirmed after ${waited}s"
      return 0
    fi
    echo -n "."
  done
  echo
  echo "  NOT CONFIRMED: $id sent no heartbeat reporting $expected within ${VERIFY_TIMEOUT}s"
  if [ -n "$reported" ]; then
    echo "  It is alive, but its newest heartbeat since the flash reports $reported"
  else
    echo "  It has sent no heartbeat with a firmware version since the flash:"
    echo "  either it did not come back, or it is still running the old firmware"
  fi
  return 1
}

flash_one() {
  local id="$1" loc="$2" config_ip="$3" typ="$4" want_mac="$5"
  local dtype ip target
  if [ "$typ" = "climate" ]; then dtype=1; else dtype=0; fi
  [ "$config_ip" = "-" ] && config_ip=""
  [ "$want_mac" = "-" ] && want_mac=""

  if [ -n "$USB_PORT" ]; then
    # The cable picks the board; there is no address to get wrong.
    target="$USB_PORT"
    echo "--- $id ($loc, $typ) over USB on $USB_PORT ---"
  else
    ip="$(resolve_ip "$id" "$config_ip")"
    [ -n "$ip" ] || { echo "--- $id ---"; echo "  SKIP: $id.local does not resolve and the config has no ip"; return 1; }
    target="$ip"
    echo "--- $id ($loc, $typ) at $ip ---"
    if [ -n "$config_ip" ] && [ "$ip" != "$config_ip" ]; then
      echo "  note: $id.local is at $ip; sensors-config.json still says $config_ip"
    fi

    if ! ping -c 1 -W 2000 "$ip" >/dev/null 2>&1; then
      echo "  SKIP: no ping response"; return 1
    fi

    # Is the board at this address really this device?
    if [ "$MAC_CHECK" -eq 1 ]; then
      local have_mac
      want_mac="$(norm_mac "$want_mac")"
      have_mac="$(mac_of_ip "$ip")"
      if [ -z "$want_mac" ]; then
        echo "  ABORT: sensors-config.json has no mac for $id, so the board cannot be identified"
        return 1
      elif [ -z "$have_mac" ]; then
        echo "  ABORT: cannot read the MAC of $ip from this machine (not on the same LAN?)"
        echo "  Pass --no-mac-check only if you are certain $ip is $id"
        return 1
      elif [ "$have_mac" != "$want_mac" ]; then
        echo "  ABORT: $ip is $have_mac, but $id is $want_mac"
        echo "  That address now belongs to a different board. Nothing was flashed."
        return 1
      fi
      echo "  identity confirmed: $ip is $have_mac"
    else
      echo "  MAC check skipped (--no-mac-check)"
    fi
  fi

  if [ "$DRYRUN" -eq 1 ]; then
    echo "  DRY-RUN: would build DEVICE_ID=\"$id\" DEVICE_LOCATION=\"$loc\" DEVICE_TYPE=$dtype ($typ) -> $target"
    return 0
  fi

  echo "  building with its own identity..."
  # config.h #ifndef-guards these, so -D wins. Verified by inspecting the ELF below.
  PLATFORMIO_BUILD_FLAGS="-DDEVICE_ID=\\\"$id\\\" -DDEVICE_LOCATION=\\\"$loc\\\" -DDEVICE_TYPE=$dtype" \
    pio run -e "$ENVNAME" >"/tmp/build_$id.log" 2>&1 \
    || { echo "  BUILD FAILED (see /tmp/build_$id.log)"; return 1; }

  # Prove the binary carries the right identity before it touches the hardware.
  local elf=.pio/build/$ENVNAME/firmware.elf
  # Collect first, then match. `strings | grep -q` would SIGPIPE strings once grep
  # exits early, and under `set -o pipefail` that reports failure on a SUCCESSFUL
  # match — a false abort.
  local found_ids found_locs
  found_ids=" $(strings "$elf" 2>/dev/null | grep -E '^sensor-[0-9]+$' | sort -u | tr '\n' ' ')"
  found_locs=" $(strings "$elf" 2>/dev/null | grep -E '^[a-z]+-room$' | sort -u | tr '\n' ' ')"
  case "$found_ids" in
    *" $id "*) ;;
    *) echo "  ABORT: binary carries [$found_ids] not '$id' — identity flag did not apply"; return 1;;
  esac
  case "$found_locs" in
    *" $loc "*) ;;
    *) echo "  ABORT: binary carries [$found_locs] not '$loc'"; return 1;;
  esac
  # Device-type check via LINKED SYMBOLS, not strings. String markers are
  # unreliable here: the web dashboard embeds both "moisture=" and "humidity="
  # regardless of type, and the climate measurement name is present in every
  # build. The DHT library, however, is only linked when DEVICE_TYPE is climate.
  # Count into a variable first — `nm | grep -c` under `set -o pipefail` would
  # SIGPIPE and misreport.
  local dht_syms
  dht_syms="$(nm "$elf" 2>/dev/null | grep -c '_ZN3DHT' || true)"
  dht_syms="${dht_syms//[^0-9]/}"; dht_syms="${dht_syms:-0}"
  if [ "$typ" = "climate" ] && [ "$dht_syms" -eq 0 ]; then
    echo "  ABORT: climate build has no DHT symbols — DEVICE_TYPE did not apply"; return 1
  fi
  if [ "$typ" = "soil" ] && [ "$dht_syms" -gt 0 ]; then
    echo "  ABORT: soil build linked $dht_syms DHT symbols — built as CLIMATE by mistake"; return 1
  fi
  echo "  identity verified in binary: $id / $loc / $typ"

  # The exact build in this binary ("2.5.0+1a2b3c4"). The board reports the same
  # string in its heartbeat, which is how the flash is confirmed below.
  local build
  build="$(strings "$elf" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\+[A-Za-z0-9._-]+$' | sort -u)"
  if [ -z "$build" ] || [ "$(printf '%s\n' "$build" | wc -l | tr -d ' ')" -ne 1 ]; then
    echo "  ABORT: expected exactly one version string in the binary, found: [$(printf '%s' "$build" | tr '\n' ' ')]"
    return 1
  fi
  echo "  build: $build"
  local flash_started
  flash_started="$(date +%s)"

  # ArduinoOTA answers the UDP invitation from loop(). A board busy with a sensor
  # read or an InfluxDB POST can miss espota's 10s window, which surfaces as
  # "[ERROR]: No Answer" even though the board is perfectly healthy. Observed
  # hit rate on an idle-ish fleet was roughly 4 of 9 on any single attempt, so
  # retry rather than treating the first miss as a failure.
  #
  # Do NOT "check readiness" by sending an invitation first: that opens a real
  # OTA session the board then waits on, and the genuine upload gets No Answer.
  local attempt rc=1 attempts=5
  [ -n "$USB_PORT" ] && attempts=1
  for attempt in $(seq 1 "$attempts"); do
    echo "  uploading to $target (attempt $attempt/$attempts)..."
    PLATFORMIO_BUILD_FLAGS="-DDEVICE_ID=\\\"$id\\\" -DDEVICE_LOCATION=\\\"$loc\\\" -DDEVICE_TYPE=$dtype" \
      pio run -e "$ENVNAME" --target upload --upload-port "$target" >"/tmp/ota_$id.log" 2>&1
    rc=$?
    [ $rc -eq 0 ] && break
    [ "$attempt" -eq "$attempts" ] && break
    if grep -q "Authentication Failed" "/tmp/ota_$id.log"; then
      echo "  AUTH REJECTED — the board is not running the password in OTA_AUTH_PASSWORD"
      echo "  (during a rotation set OTA_AUTH_PASSWORD to the OLD password)"
      return 1
    fi
    echo "    no answer; retrying in 8s"
    sleep 8
  done
  if [ $rc -ne 0 ]; then
    echo "  UPLOAD FAILED after $attempts attempt(s) (see /tmp/ota_$id.log)"; tail -4 "/tmp/ota_$id.log" | sed 's/^/    /'; return 1
  fi
  echo "  uploaded"

  confirm_running "$id" "$build" "$flash_started"
}

# Confirming a flash needs to read InfluxDB, so fail before touching any board
# if that is not possible. A dry run flashes nothing and needs no token.
TOK=""
if [ "$DRYRUN" -eq 0 ]; then
  TOK="$(read_token)"
  [ -n "$TOK" ] || { echo "could not read the InfluxDB read token from the Pi ($PI)"; exit 1; }
fi

FLASHED=""; FAILED=""

do_device() {
  local id="$1" loc="$2" ip="$3" typ="$4" mac="$5"
  if flash_one "$id" "$loc" "$ip" "$typ" "$mac"; then
    FLASHED="$FLASHED $id"; return 0
  fi
  FAILED="$FAILED $id"; return 1
}

if [ -n "$ONLY" ]; then
  line="$(printf '%s\n' "$DEVICES" | awk -F'\t' -v id="$ONLY" '$1==id')"
  [ -n "$line" ] || { echo "no such device: $ONLY"; exit 1; }
  IFS=$'\t' read -r id loc ip typ mac <<< "$line"
  do_device "$id" "$loc" "$ip" "$typ" "$mac"
else
  echo "=== PHASE 1: canary ($CANARY) ==="
  cline="$(printf '%s\n' "$DEVICES" | awk -F'\t' -v id="$CANARY" '$1==id')"
  [ -n "$cline" ] || { echo "canary $CANARY not in config"; exit 1; }
  IFS=$'\t' read -r cid cloc cip ctyp cmac <<< "$cline"
  if ! do_device "$cid" "$cloc" "$cip" "$ctyp" "$cmac"; then
    echo
    echo "Canary failed. No other board was touched."
    exit 1
  fi

  if [ "$DRYRUN" -eq 0 ]; then
    echo
    echo "The canary is running the new build and reporting to InfluxDB."
    printf "Flash the remaining devices? (y/n) "; read -r reply
    case "$reply" in [Yy]*) ;; *) echo "Stopped after canary."; exit 0;; esac
  fi

  echo
  echo "=== PHASE 2: remaining devices ==="
  # Read the list on fd 3 so nothing inside the loop (ssh, pio) can eat it.
  while IFS=$'\t' read -r id loc ip typ mac <&3; do
    [ "$id" = "$CANARY" ] && continue
    if ! do_device "$id" "$loc" "$ip" "$typ" "$mac" && [ "$KEEP_GOING" -eq 0 ] && [ "$DRYRUN" -eq 0 ]; then
      echo
      echo "Stopping: $id failed, and the boards after it have not been touched."
      echo "Fix it and re-run (boards already on this build are flashed again, which is harmless),"
      echo "or pass --keep-going to carry on past failures."
      break
    fi
    [ "$DRYRUN" -eq 1 ] || sleep 3
  done 3<<< "$DEVICES"
fi

echo
echo "=== Summary ==="
echo "  flashed:${FLASHED:- none}"
echo "  failed :${FAILED:- none}"
[ -n "$FAILED" ] && exit 1
exit 0
