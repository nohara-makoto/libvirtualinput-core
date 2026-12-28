#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P16b M4 SDL HIDAPI integration: touch sequence, Switch HIDAPI,
# Sunshine rumble queue via hidraw, hotplug, multi-controller.
# Kernel vs preload comparisons use the same creators/checkers.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
BIN="${SUNSHINE_TEST_BIN:-/tmp/opencode/p13b/sunshine/build/tests/test_sunshine}"
WORK="$(mktemp -d /tmp/opencode/p16b_int.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT
mkdir -p "$SCRIPT_DIR/results/integration"

PROBE="$WORK/uhid_ps_probe"
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
  || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }
gcc -O2 -Wall $(pkg-config --cflags sdl2) "$ROOT/tests/upstream/p15/sdl_state_check.c" -o "$WORK/sdl2_state" $(pkg-config --libs sdl2) >"$WORK/sdl2s_build.log" 2>&1 \
  || { cat "$WORK/sdl2s_build.log" >&2; echo "FAIL: sdl2 state checker build"; exit 1; }
gcc -O2 -Wall $(pkg-config --cflags sdl2) "$ROOT/tests/upstream/p14/sdl_ps_check.c" -o "$WORK/sdl2_ps" $(pkg-config --libs sdl2) >"$WORK/sdl2ps_build.log" 2>&1 \
  || { cat "$WORK/sdl2ps_build.log" >&2; echo "FAIL: sdl2 ps checker build"; exit 1; }
gcc -O2 -Wall $(pkg-config --cflags sdl2) "$SCRIPT_DIR/../p16a/sdl_hotplug_kernel.c" -o "$WORK/sdl_hotplug" $(pkg-config --libs sdl2) >"$WORK/hotplug_build.log" 2>&1 \
  || { cat "$WORK/hotplug_build.log" >&2; echo "FAIL: hotplug checker build"; exit 1; }
[ -x "$BUILD/uhid_switch_producer" ] || { echo "FAIL: build uhid_switch_producer first"; exit 1; }
[ -f "$BUILD/libvinput-udev.so" ] || { echo "FAIL: libvinput-udev.so missing"; exit 1; }
PRE="$BUILD/libvinput-preload.so"
UDEVLIB="$BUILD/libvinput-udev.so"
FAIL=0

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
        hid = d; break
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

wait_any_node() { # $1=mode $2=workdir
  for _ in $(seq 1 250); do
    if [ "$1" = real ]; then
      OUT=$(discover_real)
    else
      OUT=$(python3 - "$2/devlist.json" <<'PYEOF'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    for x in d['devices']:
        print(f"{x['name']}|{x['event_node']}")
except Exception:
    pass
PYEOF
)
    fi
    echo "$OUT" | grep -q "Wireless Controller|" && return 0
    sleep 0.05
  done
  return 1
}

start_broker() { # $1=workdir ; sets DPID
  export XDG_RUNTIME_DIR="$1/run" VINPUT_SOCKET="$1/run/control.sock"
  mkdir -p -m700 "$XDG_RUNTIME_DIR"
  "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$1/daemon.log" 2>&1 &
  DPID=$!
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
}

# ---- 1. DS5 touch sequence via HIDAPI (kernel vs preload) ----
touch_one() {
  local mode="$1"
  local W="$WORK/touch_$mode"
  mkdir -p "$W"
  local DPID="" CPID=""
  if [ "$mode" = preload ]; then
    start_broker "$W"
    ( for _ in $(seq 1 300); do
        VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
        grep -q "hidraw_node" "$W/devlist.json" 2>/dev/null && break
        sleep 0.05
      done ) &
    local POLL=$!
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
      P14_DEVLIST_JSON="$W/devlist.json" P14_TOUCH_SEQ=1 P14_GO_FILE="$W/go.txt" P14_GO2_FILE="$W/go2.txt" P14_STATE_HOLD_MS=3000 \
      timeout 60 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
    CPID=$!
    wait $POLL 2>/dev/null || true
    wait_any_node preload "$W" || { echo "FAIL touch/$mode discovery"; return 1; }
    LD_PRELOAD="$PRE:$UDEVLIB" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
      SDL_VIDEODRIVER=dummy timeout 45 "$WORK/sdl2_state" "$W/go.txt" "$W/go2.txt" 20000 >"$W/sdl.log" 2>&1 &
  else
    env -u LD_PRELOAD P14_TOUCH_SEQ=1 P14_GO_FILE="$W/go.txt" P14_GO2_FILE="$W/go2.txt" P14_STATE_HOLD_MS=3000 \
      timeout 60 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
    CPID=$!
    wait_any_node real "$W" || { echo "FAIL touch/$mode discovery"; return 1; }
    SDL_VIDEODRIVER=dummy timeout 45 "$WORK/sdl2_state" "$W/go.txt" "$W/go2.txt" 20000 >"$W/sdl.log" 2>&1 &
  fi
  local KP=$!
  wait $KP; local krc=$?
  wait $CPID 2>/dev/null || true
  [ -n "$DPID" ] && { kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true; }
  echo "[touch/$mode] checker-rc=$krc"
  [ "$krc" -eq 0 ] || return 1
}

touch_one kernel || FAIL=1
touch_one preload || FAIL=1
if ! python3 - "$WORK/touch_kernel/creator.log" "$WORK/touch_kernel/sdl.log" "$WORK/touch_preload/creator.log" "$WORK/touch_preload/sdl.log" <<'PYEOF'
import re, sys

def marks(path):
    out = {}
    for line in open(path, errors="replace"):
        m = re.match(r"MARK (\S+) (\d+)", line)
        if m: out[m.group(1)] = int(m.group(2))
    return out

def samples(path):
    out = []
    pat = re.compile(r"SDLSAMPLE t=(\d+) .* touch=(-?\d+) tf0=(-?\d+),([-\d.]+),([-\d.]+)")
    for line in open(path, errors="replace"):
        m = re.search(pat, line)
        if m:
            out.append((int(m.group(1)), int(m.group(2)), int(m.group(3)), float(m.group(4)), float(m.group(5))))
    return out

def phase_sample(mk, ss, mark):
    t0 = mk.get(mark)
    if t0 is None or not ss: return None
    cand = [s for s in ss if s[0] >= t0 + 800]
    return cand[0] if cand else None

fails = []
data = {}
for side, clog, slog in (("kernel", sys.argv[1], sys.argv[2]), ("preload", sys.argv[3], sys.argv[4])):
    mk, ss = marks(clog), samples(slog)
    data[side] = {}
    for ph in ("touch1", "touch2", "touch_partial", "touch_released"):
        s = phase_sample(mk, ss, ph)
        data[side][ph] = s
        if s is None:
            fails.append(f"{side}:{ph} no sample")
    # assertions on actual values (not merely equal neutral states)
    def sm(ph): return data[side].get(ph)
    if sm("touch1") and not (sm("touch1")[2] == 1 and sm("touch1")[1] >= 1):
        fails.append(f"{side}:touch1 finger0 not down: {sm('touch1')}")
    if sm("touch2") and not (sm("touch2")[2] == 1 and sm("touch2")[1] == 2):
        fails.append(f"{side}:touch2 expected 2 fingers finger0 down: {sm('touch2')}")
    if sm("touch_partial") and not (sm("touch_partial")[2] == 1 and sm("touch_partial")[1] >= 1):
        # SDL HIDAPI keeps inactive finger objects in the count; the
        # finger-0 down flag + moved position are the release evidence.
        fails.append(f"{side}:partial expected finger0 down: {sm('touch_partial')}")
    if sm("touch1") and sm("touch_partial"):
        if abs(sm("touch_partial")[3] - sm("touch1")[3]) < 0.02:
            fails.append(f"{side}:finger0 did not move touch1->partial: {sm('touch1')} vs {sm('touch_partial')}")
    if sm("touch_released") and sm("touch_released")[2] == 1:
        fails.append(f"{side}:released finger0 still down: {sm('touch_released')}")
for ph in ("touch1", "touch2", "touch_partial", "touch_released"):
    a, b = data["kernel"].get(ph), data["preload"].get(ph)
    if a and b:
        if a[1] != b[1] or a[2] != b[2] or abs(a[3] - b[3]) > 0.02 or abs(a[4] - b[4]) > 0.02:
            fails.append(f"{ph} kernel/preload mismatch kernel={a} preload={b}")
for f in fails: print("DIFF", f)
print("TOUCH_VERDICT=" + ("FAIL" if fails else "PASS"))
sys.exit(1 if fails else 0)
PYEOF
then
  echo "FAIL: hidapi touch differential"
  FAIL=1
else
  echo "touch differential PASS"
fi
cp "$WORK/touch_kernel/sdl.log" "$SCRIPT_DIR/results/integration/touch.kernel.log" || { echo "FAIL: evidence copy touch kernel"; FAIL=1; }
cp "$WORK/touch_preload/sdl.log" "$SCRIPT_DIR/results/integration/touch.preload.log" || { echo "FAIL: evidence copy touch preload"; FAIL=1; }

# ---- 2. Switch Pro via SDL2 HIDAPI (kernel vs preload) ----
switch_one() {
  local mode="$1"
  local W="$WORK/switch_$mode"
  mkdir -p "$W"
  local DPID="" CPID=""
  if [ "$mode" = preload ]; then
    start_broker "$W"
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
      timeout 60 "$BUILD/uhid_switch_producer" integ1 >"$W/creator.log" 2>&1 &
    CPID=$!
    sleep 2
    LD_PRELOAD="$PRE:$UDEVLIB" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
      timeout 25 "$WORK/sdl2_ps" >"$W/sdl.log" 2>&1
    local krc=$?
  else
    env -u LD_PRELOAD timeout 60 "$BUILD/uhid_switch_producer" integ1 >"$W/creator.log" 2>&1 &
    CPID=$!
    sleep 2
    timeout 25 "$WORK/sdl2_ps" >"$W/sdl.log" 2>&1
    local krc=$?
  fi
  kill $CPID 2>/dev/null || true; wait $CPID 2>/dev/null || true
  [ -n "$DPID" ] && { kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true; }
  echo "[switch/$mode] checker-rc=$krc"
  [ "$krc" -eq 0 ] || return 1
  grep -q "SDLCHECK opened" "$W/sdl.log" || return 1
  grep -q "SDLCHECK sensor 2 has=1" "$W/sdl.log" || return 1
  grep -q "SDLCHECK rumble rc=0" "$W/sdl.log" || return 1
}
switch_one kernel || { echo "FAIL: switch kernel"; FAIL=1; }
switch_one preload || { echo "FAIL: switch preload"; FAIL=1; }
if grep -E "^SDLCHECK (axis|sensor|touchpads|rumble)" "$WORK/switch_kernel/sdl.log" > "$WORK/sw_k.txt" && \
   grep -E "^SDLCHECK (axis|sensor|touchpads|rumble)" "$WORK/switch_preload/sdl.log" > "$WORK/sw_p.txt" && \
   diff -u "$WORK/sw_k.txt" "$WORK/sw_p.txt" > "$WORK/sw_diff.txt" 2>&1; then
  echo "switch HIDAPI differential PASS"
else
  echo "FAIL: switch HIDAPI differential"; cat "$WORK/sw_diff.txt" >&2; FAIL=1
fi
cp "$WORK/switch_kernel/sdl.log" "$SCRIPT_DIR/results/integration/switch.kernel.log" || { echo "FAIL: evidence copy switch kernel"; FAIL=1; }
cp "$WORK/switch_preload/sdl.log" "$SCRIPT_DIR/results/integration/switch.preload.log" || { echo "FAIL: evidence copy switch preload"; FAIL=1; }

# ---- 3. Rumble to Sunshine feedback queue via hidraw (preload, HIDAPI on) ----
if [ -x "$BIN" ]; then
  W="$WORK/sunshine"; mkdir -p -m700 "$W/run"
  export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
  "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
  DPID=$!
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
  (cd "$W" && env P13C_MODE=evdev_legacy P13C_PROFILE=ds5 P13C_DURATION_MS=12000 \
    P13C_RESULT="$W/result.txt" P13C_RAW_FILE="$W/raw.txt" \
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BIN" --gtest_filter='P13cE2E.ForwardsUhidRumble' >"$W/sunshine.log" 2>&1) &
  SPID=$!
  for _ in $(seq 1 200); do grep -q "^READY" "$W/result.txt" 2>/dev/null && break; sleep 0.05; done
  LD_PRELOAD="$PRE:$UDEVLIB" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    timeout 30 "$WORK/sdl2_ps" >"$W/sdl.log" 2>&1
  SRC2=$?
  wait $SPID 2>/dev/null; SRC=$?
  kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true
  if [ "$SRC2" -eq 0 ] && grep -q "FB .* 3 40092 30069" "$W/result.txt" 2>/dev/null && grep -q "touchpads=1" "$W/sdl.log"; then
    echo "sunshine rumble via hidraw PASS"
  else
    echo "FAIL: sunshine rumble via hidraw (sdl=$SRC2 sunshine=$SRC)"
    FAIL=1
  fi
  cp "$W/sdl.log" "$SCRIPT_DIR/results/integration/sunshine_sdl.log" || { echo "FAIL: evidence copy sunshine sdl"; FAIL=1; }
  cp "$W/result.txt" "$SCRIPT_DIR/results/integration/sunshine_result.txt" 2>/dev/null || { echo "FAIL: evidence copy sunshine result"; FAIL=1; }
else
  echo "FAIL: Sunshine test binary missing at $BIN (set SUNSHINE_TEST_BIN)"
  FAIL=1
fi

# ---- 4. Hotplug under preload (HIDAPI) ----
W="$WORK/hotplug"; mkdir -p "$W"
start_broker "$W"
LD_PRELOAD="$PRE:$UDEVLIB" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
  timeout 40 "$WORK/sdl_hotplug" >"$W/hotplug.log" 2>&1 &
KP=$!
sleep 3
( for _ in $(seq 1 300); do
    VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
    grep -q "hidraw_node" "$W/devlist.json" 2>/dev/null && break
    sleep 0.05
  done ) &
POLL=$!
LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
  P14_DEVLIST_JSON="$W/devlist.json" P14_STATE_HOLD_MS=20000 \
  timeout 40 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
CPID=$!
wait $POLL 2>/dev/null || true
wait $KP; KRC=$?
kill $CPID 2>/dev/null || true; wait $CPID 2>/dev/null || true
kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true
if [ "$KRC" -eq 0 ] && grep -q "HOTPLUG added" "$W/hotplug.log" && grep -q "HOTPLUG rumble rc=0" "$W/hotplug.log"; then
  echo "hotplug preload PASS"
else
  echo "FAIL: hotplug preload (rc=$KRC)"; cat "$W/hotplug.log" >&2; FAIL=1
fi
cp "$W/hotplug.log" "$SCRIPT_DIR/results/integration/hotplug_preload.log" || { echo "FAIL: evidence copy hotplug"; FAIL=1; }

# ---- 5. Multi-controller (DS5+DS4) under preload via HIDAPI ----
W="$WORK/multi"; mkdir -p "$W"
start_broker "$W"
( for _ in $(seq 1 300); do
    VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
    [ "$(grep -c hidraw_node "$W/devlist.json" 2>/dev/null)" = "2" ] && break
    sleep 0.05
  done ) &
POLL=$!
LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
  P14_DEVLIST_JSON="$W/devlist.json" P14_STATE_HOLD_MS=30000 \
  timeout 60 "$PROBE" ds5bt >"$W/creator5.log" 2>&1 &
C5=$!
# Second controller is a Switch Pro (distinct HID_UNIQ): two PS probes
# share the libvirtualhid fixed uniq, and SDL dedupes same-serial
# devices on the real kernel too (verified in P16b investigation).
LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
  timeout 60 "$BUILD/uhid_switch_producer" multi1 >"$W/creator4.log" 2>&1 &
C4=$!
wait $POLL 2>/dev/null || true
LD_PRELOAD="$PRE:$UDEVLIB" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
  timeout 30 "$WORK/sdl2_ps" >"$W/sdl.log" 2>&1
KRC=$?
kill $C5 $C4 2>/dev/null || true
wait $C5 2>/dev/null || true; wait $C4 2>/dev/null || true
kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true
if [ "$KRC" -eq 0 ] && grep -q "num_joysticks=2" "$W/sdl.log"; then
  echo "multi-controller preload PASS"
else
  echo "FAIL: multi-controller preload (rc=$KRC)"; cat "$W/sdl.log" >&2; FAIL=1
fi
cp "$W/sdl.log" "$SCRIPT_DIR/results/integration/multi_preload.log" || { echo "FAIL: evidence copy multi"; FAIL=1; }

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p16b HIDAPI integration (touch, switch, sunshine-rumble, hotplug, multi)"
  exit 0
fi
echo "FAIL: p16b HIDAPI integration (logs under $WORK)"
exit 1
