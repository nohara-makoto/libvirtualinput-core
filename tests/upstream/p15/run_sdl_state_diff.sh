#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P15 SDL state differential: real kernel vs libvirtualinput preload.
#
# The same creator probe (libvirtualhid UHID backend, DS5 BT profile,
# state1 = SOUTH+TL+D-pad-up, LS 0.5/-0.25, RS -1/+1, LT 0.75; state2 =
# sensor motion + two-finger touch; state3 = neutral) and the same SDL2 /
# SDL3 sampling checker run on both paths. compare_sdl_state.py aligns
# SDL samples with creator MARK timestamps and compares neutral / state1 /
# motion phases plus sensor availability and rumble rc.
#
# Both sides run with SDL_JOYSTICK_HIDAPI=0 so SDL uses its evdev driver on
# the real kernel too. (With HIDAPI enabled SDL claims the real DS5 via
# hidraw and reports different axes/sensors/touchpad; that route is not
# provided by libvirtualinput and is out of scope for P15.)
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
WORK="$(mktemp -d /tmp/opencode/p15_sdl.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT

[ -x "$ROOT/target/debug/vinputd" ] || { echo "FAIL: build libvirtualinput first (vinputd missing)"; exit 1; }
[ -f "$BUILD/libvinput-preload.so" ] || { echo "FAIL: libvinput-preload.so missing in $BUILD"; exit 1; }
[ -f "$LVH_LIB" ] || { echo "FAIL: libvirtualhid.a missing at $LVH_LIB (set LVH_LIB)"; exit 1; }

PROBE="$WORK/uhid_ps_probe"
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
  || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }

SDL2_BIN="" SDL3_BIN=""
if pkg-config --exists sdl2; then
  gcc -O2 -Wall -Wextra $(pkg-config --cflags sdl2) "$SCRIPT_DIR/sdl_state_check.c" -o "$WORK/sdl2_check" $(pkg-config --libs sdl2) >"$WORK/sdl2_build.log" 2>&1 \
    && SDL2_BIN="$WORK/sdl2_check" || echo "sdl2 BLOCKED build-failed (see $WORK/sdl2_build.log)"
else
  echo "sdl2 BLOCKED pkg-config-sdl2-missing"
fi
if pkg-config --exists sdl3; then
  gcc -O2 -Wall -Wextra $(pkg-config --cflags sdl3) "$SCRIPT_DIR/sdl3_state_check.c" -o "$WORK/sdl3_check" $(pkg-config --libs sdl3) >"$WORK/sdl3_build.log" 2>&1 \
    && SDL3_BIN="$WORK/sdl3_check" || echo "sdl3 BLOCKED build-failed (see $WORK/sdl3_build.log)"
else
  echo "sdl3 BLOCKED pkg-config-sdl3-missing"
fi
[ -n "$SDL2_BIN" ] && [ -n "$SDL3_BIN" ] || { echo "FAIL: SDL checker unavailable (logs under $WORK)"; exit 1; }

# Comparator self-check: unreadable/empty logs must FAIL.
python3 "$SCRIPT_DIR/compare_sdl_state.py" x "$WORK/nope" "$WORK/nope" "$WORK/nope" "$WORK/nope" >/dev/null 2>&1
[ "$?" -eq 1 ] || { echo "FAIL: compare_sdl_state self-check"; exit 1; }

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

wait_node() { # $1 = node path pattern to grep in discovery output
  local mode="$1" out=""
  for _ in $(seq 1 200); do
    if [ "$mode" = real ]; then out=$(discover_real); else out=$(discover_preload "$W/devlist.json"); fi
    echo "$out" | grep -q "Wireless Controller|" && echo "$out" | grep -q "Motion Sensors|" && echo "$out" | grep -q "Touchpad|" && return 0
    sleep 0.05
  done
  return 1
}

run_one() {
  local mode="$1" ver="$2" checker="$3"
  W="$WORK/${mode}_${ver}"
  mkdir -p "$W"
  local DPID="" PRE="$BUILD/libvinput-preload.so"
  if [ "$mode" = preload ]; then
    export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
    mkdir -p -m700 "$XDG_RUNTIME_DIR"
    "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
    DPID=$!
    for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
    ( for _ in $(seq 1 200); do
        VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
        grep -q "Touchpad" "$W/devlist.json" 2>/dev/null && break
        sleep 0.05
      done ) &
    local POLL=$!
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
      P14_DEVLIST_JSON="$W/devlist.json" P14_DPAD_UP=1 P14_STATE_HOLD_MS=3000 \
      P14_GO_FILE="$W/go.txt" P14_GO2_FILE="$W/go2.txt" \
      timeout 30 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
    local CPID=$!
    wait $POLL 2>/dev/null || true
  else
    env -u LD_PRELOAD P14_DPAD_UP=1 P14_STATE_HOLD_MS=3000 \
      P14_GO_FILE="$W/go.txt" P14_GO2_FILE="$W/go2.txt" \
      timeout 30 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
    local CPID=$!
  fi
  if ! wait_node "$mode"; then
    echo "FAIL: $mode/$ver discovery"
    kill $CPID 2>/dev/null || true
    [ -n "$DPID" ] && kill $DPID 2>/dev/null || true
    return 1
  fi
  # Let the creator's initial neutral report settle before the checker
  # opens, so neither side receives a live initial-state burst after open
  # (the kernel does not replay state to new readers; timing must match).
  sleep 2
  if [ "$mode" = preload ]; then
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
      SDL_JOYSTICK_HIDAPI=0 SDL_VIDEODRIVER=dummy timeout 25 "$checker" "$W/go.txt" "$W/go2.txt" 9000 >"$W/sdl.log" 2>&1 &
  else
    SDL_JOYSTICK_HIDAPI=0 SDL_VIDEODRIVER=dummy timeout 25 "$checker" "$W/go.txt" "$W/go2.txt" 9000 >"$W/sdl.log" 2>&1 &
  fi
  local KP=$!
  wait $CPID; local crc=$?
  wait $KP; local krc=$?
  [ -n "$DPID" ] && { kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true; }
  echo "[$mode/$ver] creator-rc=$crc sdl-rc=$krc"
  [ "$crc" -eq 0 ] && [ "$krc" -eq 0 ]
}

FAIL=0
run_one real sdl2 "$SDL2_BIN" || FAIL=1
run_one preload sdl2 "$SDL2_BIN" || FAIL=1
run_one real sdl3 "$SDL3_BIN" || FAIL=1
run_one preload sdl3 "$SDL3_BIN" || FAIL=1

if [ "$FAIL" -eq 0 ]; then
  for ver in sdl2 sdl3; do
    if python3 "$SCRIPT_DIR/compare_sdl_state.py" "$ver" \
        "$WORK/real_$ver/creator.log" "$WORK/real_$ver/sdl.log" \
        "$WORK/preload_$ver/creator.log" "$WORK/preload_$ver/sdl.log" \
        > "$WORK/compare_$ver.log" 2>&1; then
      cat "$WORK/compare_$ver.log"
    else
      cat "$WORK/compare_$ver.log" >&2
      FAIL=1
    fi
  done
fi

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p15 SDL state differential (real kernel == libvirtualinput preload)"
  mkdir -p "$SCRIPT_DIR/results"
  for d in real_sdl2 preload_sdl2 real_sdl3 preload_sdl3; do
    rm -rf "$SCRIPT_DIR/results/$d"
    cp -a "$WORK/$d" "$SCRIPT_DIR/results/$d" || { echo "FAIL: evidence copy ($d)"; exit 1; }
  done
  cp "$WORK"/compare_sdl2.log "$WORK"/compare_sdl3.log "$SCRIPT_DIR/results/" || { echo "FAIL: evidence copy (compare logs)"; exit 1; }
  exit 0
fi
echo "FAIL: p15 SDL state differential (logs under $WORK)"
exit 1
