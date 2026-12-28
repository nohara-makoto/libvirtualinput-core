#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P15a sync differential: extended touch sequence and SYN_DROPPED resync.
#
# touch: probe drives touch1 (1 finger) -> touch2 (2 fingers, plus a
#        fresh-open client) -> partial release -> full release while the
#        checker dumps evdev state at each phase; a second client that
#        never reads must still drain its queued doubletap transitions.
# flood: probe floods alternating stick reports while the checker does
#        not read; the checker must then observe SYN_DROPPED and the
#        final state.
# Both scenarios run on the real kernel and under libvirtualinput
# preload; compare_sync.py requires the expected values to be actually
# present (not merely equal neutral states).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
WORK="$(mktemp -d /tmp/opencode/p15_sync.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT

[ -x "$ROOT/target/debug/vinputd" ] || { echo "FAIL: build libvirtualinput first (vinputd missing)"; exit 1; }
[ -f "$BUILD/libvinput-preload.so" ] || { echo "FAIL: libvinput-preload.so missing in $BUILD"; exit 1; }
[ -f "$LVH_LIB" ] || { echo "FAIL: libvirtualhid.a missing at $LVH_LIB (set LVH_LIB)"; exit 1; }

PROBE="$WORK/uhid_ps_probe"
CHECK="$WORK/evdev_sync_check"
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
  || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }
gcc -O2 -Wall -Wextra -o "$CHECK" "$SCRIPT_DIR/evdev_sync_check.c" \
  || { echo "FAIL: sync checker build"; exit 1; }
python3 "$SCRIPT_DIR/compare_sync.py" touch "$WORK/nope" "$WORK/nope" >/dev/null 2>&1
[ "$?" -eq 1 ] || { echo "FAIL: compare_sync self-check"; exit 1; }

discover_real() {
  python3 - <<'PYEOF'
import glob, os
hid = None
for d in glob.glob('/sys/bus/hid/devices/*054C:0CE6*'):
    try:
        uni = open(os.path.join(d, 'uevent')).read()
    except OSError:
        continue
    if 'HID_UNIQ=02:00:00:00:00:07' in uni:
        hid = d
        break
nodes = {}
if hid:
    for inp in sorted(glob.glob(os.path.join(hid, 'input', '*'))):
        name = open(os.path.join(inp, 'name')).read().strip()
        for ev in sorted(glob.glob(os.path.join(inp, 'event*'))):
            nodes[name] = '/dev/input/' + os.path.basename(ev)
for name, node in nodes.items():
    print(f"{name}|{node}")
PYEOF
}

discover_preload() {
  python3 - "$1" <<'PYEOF'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    for x in d['devices']:
        print(f"{x['name']}|{x['event_node']}")
except Exception:
    pass
PYEOF
}

wait_nodes() { # $1=mode $2=workdir ; sets OUT
  local mode="$1" out=""
  for _ in $(seq 1 250); do
    if [ "$mode" = real ]; then out=$(discover_real); else out=$(discover_preload "$2/devlist.json"); fi
    if echo "$out" | grep -q "Wireless Controller|" && echo "$out" | grep -q "Touchpad|"; then
      OUT="$out"; return 0
    fi
    sleep 0.05
  done
  return 1
}

run_one() {
  local mode="$1" scen="$2"
  local W="$WORK/${mode}_${scen}"
  mkdir -p "$W"
  local DPID="" PRE="$BUILD/libvinput-preload.so"
  local cenv=""
  if [ "$scen" = touch ]; then cenv="P14_TOUCH_SEQ=1"; else cenv="P14_FLOOD=1"; fi
  if [ "$mode" = preload ]; then
    export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
    mkdir -p -m700 "$XDG_RUNTIME_DIR"
    "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
    DPID=$!
    for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
    ( for _ in $(seq 1 300); do
        VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
        grep -q "Touchpad" "$W/devlist.json" 2>/dev/null && break
        sleep 0.05
      done ) &
    local POLL=$!
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
      P14_DEVLIST_JSON="$W/devlist.json" env $cenv \
      timeout 60 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
    local CPID=$!
    wait $POLL 2>/dev/null || true
  else
    env -u LD_PRELOAD $cenv \
      timeout 60 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
    local CPID=$!
  fi
  if ! wait_nodes "$mode" "$W"; then
    echo "FAIL: $mode/$scen discovery"
    kill $CPID 2>/dev/null || true
    [ -n "$DPID" ] && kill $DPID 2>/dev/null || true
    return 1
  fi
  local NODE=""
  if [ "$scen" = touch ]; then
    NODE=$(echo "$OUT" | grep "Touchpad|" | head -1 | cut -d'|' -f2)
  else
    NODE=$(echo "$OUT" | grep "Wireless Controller|" | head -1 | cut -d'|' -f2)
  fi
  echo "[$mode/$scen] node=$NODE"
  if [ -z "$NODE" ]; then
    echo "FAIL: $mode/$scen node not found"
    kill $CPID 2>/dev/null || true
    [ -n "$DPID" ] && kill $DPID 2>/dev/null || true
    return 1
  fi
  if [ "$mode" = preload ]; then
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
      timeout 40 "$CHECK" "$scen" "$NODE" "$W/creator.log" >"$W/check.log" 2>&1 &
  else
    timeout 40 "$CHECK" "$scen" "$NODE" "$W/creator.log" >"$W/check.log" 2>&1 &
  fi
  local KP=$!
  wait $CPID; local crc=$?
  wait $KP; local krc=$?
  [ -n "$DPID" ] && { kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true; }
  echo "[$mode/$scen] creator-rc=$crc checker-rc=$krc"
  [ "$crc" -eq 0 ] && [ "$krc" -eq 0 ]
}

FAIL=0
for scen in touch flood; do
  run_one real "$scen" || FAIL=1
  run_one preload "$scen" || FAIL=1
done

if [ "$FAIL" -eq 0 ]; then
  for scen in touch flood; do
    if python3 "$SCRIPT_DIR/compare_sync.py" "$scen" \
        "$WORK/real_${scen}/check.log" "$WORK/preload_${scen}/check.log" \
        > "$WORK/compare_${scen}.log" 2>&1; then
      cat "$WORK/compare_${scen}.log"
    else
      cat "$WORK/compare_${scen}.log" >&2
      FAIL=1
    fi
  done
fi

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p15a sync differential (touch sequence + SYN_DROPPED flood)"
  mkdir -p "$SCRIPT_DIR/results"
  for d in real_touch preload_touch real_flood preload_flood; do
    rm -rf "$SCRIPT_DIR/results/$d"
    cp -a "$WORK/$d" "$SCRIPT_DIR/results/$d" || { echo "FAIL: evidence copy ($d)"; exit 1; }
  done
  cp "$WORK"/compare_touch.log "$WORK"/compare_flood.log "$SCRIPT_DIR/results/" || { echo "FAIL: evidence copy (compare logs)"; exit 1; }
  exit 0
fi
echo "FAIL: p15a sync differential (logs under $WORK)"
exit 1
