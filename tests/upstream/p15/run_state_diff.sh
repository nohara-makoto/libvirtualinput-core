#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P15 evdev state-query differential: real kernel vs libvirtualinput preload.
#
# The same creator probe (libvirtualhid UHID backend, DS5 BT profile) and
# the same state checker run on both paths; compare_state.py then compares
# EVIOCGKEY/EVIOCGABS/EVIOCGMTSLOTS snapshots at matched phases
# (initial / unread / after-drain / fresh-open / dup / later / final /
# after-delete). State queries must not consume events.
#
# Prerequisites: libvirtualinput built (target/debug/vinputd,
# build/libvinput-preload.so) and a libvirtualhid build for the probe
# (LVH_INC/LVH_LIB env, defaults point at the P13c candidate tree).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
WORK="$(mktemp -d /tmp/opencode/p15_run.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
[ -d "$WORK" ] || { echo "FAIL: work dir $WORK was not created"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT

[ -x "$ROOT/target/debug/vinputd" ] || { echo "FAIL: build libvirtualinput first (vinputd missing)"; exit 1; }
[ -f "$BUILD/libvinput-preload.so" ] || { echo "FAIL: libvinput-preload.so missing in $BUILD"; exit 1; }
[ -f "$LVH_LIB" ] || { echo "FAIL: libvirtualhid.a missing at $LVH_LIB (set LVH_LIB)"; exit 1; }

PROBE="$WORK/uhid_ps_probe"
CHECK="$WORK/evdev_state_check"
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
  || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }
gcc -O2 -Wall -Wextra -o "$CHECK" "$SCRIPT_DIR/evdev_state_check.c" \
  || { echo "FAIL: checker build"; exit 1; }
# Differential self-check: the comparator must reject a tampered log.
python3 "$SCRIPT_DIR/compare_state.py" "$WORK/nonexistent" "$WORK/nonexistent" "$WORK/nonexistent" "$WORK/nonexistent" >/dev/null 2>&1
[ "$?" -eq 1 ] || { echo "FAIL: compare_state self-check (missing logs must FAIL)"; exit 1; }

discover_real() {
  python3 - "$WORK/real" <<'PYEOF'
import glob, os, sys
w = sys.argv[1]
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
  python3 - "$WORK/preload/devlist.json" <<'PYEOF'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    for x in d['devices']:
        print(f"{x['name']}|{x['event_node']}")
except Exception:
    pass
PYEOF
}

run_mode() {
  local mode="$1"
  local W="$WORK/$mode"
  mkdir -p "$W"
  export P14_GO_FILE="$W/go.txt" P14_GO2_FILE="$W/go2.txt" P14_STATE_HOLD_MS=3000
  local DPID=""
  if [ "$mode" = real ]; then
    env -u LD_PRELOAD P14_GO_FILE="$W/go.txt" P14_GO2_FILE="$W/go2.txt" P14_STATE_HOLD_MS=3000 \
      timeout 30 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
    CPID=$!
    local OUT=""
    for _ in $(seq 1 200); do
      OUT=$(discover_real)
      [ -n "$OUT" ] && break
      sleep 0.05
    done
  else
    export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
    mkdir -p -m700 "$XDG_RUNTIME_DIR"
    "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
    DPID=$!
    for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
    local PRE="$BUILD/libvinput-preload.so"
    ( for _ in $(seq 1 200); do
        VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
        grep -q "Wireless Controller\"" "$W/devlist.json" 2>/dev/null && grep -q "Touchpad" "$W/devlist.json" 2>/dev/null && break
        sleep 0.05
      done ) &
    local POLL=$!
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
      P14_DEVLIST_JSON="$W/devlist.json" P14_GO_FILE="$W/go.txt" P14_GO2_FILE="$W/go2.txt" P14_STATE_HOLD_MS=3000 \
      timeout 30 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
    CPID=$!
    wait $POLL 2>/dev/null || true
    local OUT=""
    OUT=$(discover_preload)
  fi
  local GAMEPAD_NODE TOUCH_NODE
  GAMEPAD_NODE=$(echo "$OUT" | grep "Wireless Controller|" | head -1 | cut -d'|' -f2)
  TOUCH_NODE=$(echo "$OUT" | grep "Touchpad|" | head -1 | cut -d'|' -f2)
  echo "[$mode] gamepad=$GAMEPAD_NODE touchpad=$TOUCH_NODE"
  if [ -z "$GAMEPAD_NODE" ] || [ -z "$TOUCH_NODE" ]; then
    echo "FAIL: $mode discovery failed"
    kill $CPID 2>/dev/null || true
    [ -n "$DPID" ] && { kill $DPID 2>/dev/null || true; }
    return 1
  fi
  local C1="" C2=""
  if [ "$mode" = real ]; then
    timeout 25 "$CHECK" "$GAMEPAD_NODE" "$W/go.txt" "$W/go2.txt" "$W/creator.log" >"$W/check_gamepad.log" 2>&1 &
    C1=$!
    timeout 25 "$CHECK" "$TOUCH_NODE" "$W/go.txt" "$W/go2.txt" "$W/creator.log" >"$W/check_touchpad.log" 2>&1 &
    C2=$!
  else
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
      timeout 25 "$CHECK" "$GAMEPAD_NODE" "$W/go.txt" "$W/go2.txt" "$W/creator.log" >"$W/check_gamepad.log" 2>&1 &
    C1=$!
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
      timeout 25 "$CHECK" "$TOUCH_NODE" "$W/go.txt" "$W/go2.txt" "$W/creator.log" >"$W/check_touchpad.log" 2>&1 &
    C2=$!
  fi
  wait $CPID; local crc=$?
  wait $C1; local crc1=$?
  wait $C2; local crc2=$?
  if [ -n "$DPID" ]; then kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true; fi
  echo "[$mode] creator-rc=$crc checker-rc=$crc1/$crc2"
  [ "$crc" -eq 0 ] && [ "$crc1" -eq 0 ] && [ "$crc2" -eq 0 ]
}

FAIL=0
run_mode real || FAIL=1
run_mode preload || FAIL=1

if [ "$FAIL" -eq 0 ]; then
  if python3 "$SCRIPT_DIR/compare_state.py" \
      "$WORK/real/check_gamepad.log" "$WORK/real/check_touchpad.log" \
      "$WORK/preload/check_gamepad.log" "$WORK/preload/check_touchpad.log" \
      > "$WORK/compare.log" 2>&1; then
    cat "$WORK/compare.log"
    echo "PASS: p15 state differential (real kernel == libvirtualinput preload)"
    mkdir -p "$SCRIPT_DIR/results"
    rm -rf "$SCRIPT_DIR/results/real_kernel" "$SCRIPT_DIR/results/preload"
    cp -a "$WORK/real" "$SCRIPT_DIR/results/real_kernel" || { echo "FAIL: evidence copy (real)"; exit 1; }
    cp -a "$WORK/preload" "$SCRIPT_DIR/results/preload" || { echo "FAIL: evidence copy (preload)"; exit 1; }
    cp "$WORK/compare.log" "$SCRIPT_DIR/results/compare.log" || { echo "FAIL: evidence copy (compare.log)"; exit 1; }
    exit 0
  fi
  cat "$WORK/compare.log" >&2
fi
echo "FAIL: p15 state differential (logs under $WORK)"
exit 1
