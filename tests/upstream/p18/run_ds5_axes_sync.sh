#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P18a Phase A: DS5 axis-value re-evaluation with synchronized producer.
#
# Background: P17e's ds5sim measured SDL axes as neutral (128) under
# preload while the real kernel yields the state1 values. Diagnosis:
# the creator probe spends ~4 s in evdev capability acquisition
# (100x20ms open retries per node; under preload the open fails EACCES)
# before it prints MARK state1 / SET_STATE1, so P17e's short-lived
# checker finished before state1 was ever sent. This script reuses the
# P15/P16 synchronized checker (sdl_state_check with GO/GO2 files):
# the checker signals the creator to set state1, the creator holds it,
# and the checker samples axes/buttons during that window. Kernel and
# preload results must match exactly; a mismatch would prove a product
# (hidraw delivery) defect, a match proves test orchestration was the
# cause. The third condition (preload + Wayland simultaneous) lives in
# p17/container_test.sh's DS5 section, which uses the same checker.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
PRE="$BUILD/libvinput-preload.so"
UDEVLIB="$BUILD/libvinput-udev.so"
OUT="$SCRIPT_DIR/results"
mkdir -p "$OUT"
WORK="$(mktemp -d /tmp/opencode/p18a_ds5sync.XXXXXX)"
echo "work dir: $WORK"

PROBE="$BUILD/uhid_ps_probe"
if [ ! -x "$PROBE" ]; then
  [ -f "$LVH_LIB" ] || { echo "FAIL: libvirtualhid.a missing at $LVH_LIB (set LVH_LIB)"; exit 1; }
  c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
    -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
    || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }
fi
CHECKER="$BUILD/sdl2_state_check"
gcc -O2 -Wall $(pkg-config --cflags sdl2) "$ROOT/tests/upstream/p15/sdl_state_check.c" \
  -o "$CHECKER" $(pkg-config --libs sdl2) >"$WORK/checker_build.log" 2>&1 \
  || { cat "$WORK/checker_build.log" >&2; echo "FAIL: checker build"; exit 1; }
[ -e /dev/uhid ] || { echo "FAIL: /dev/uhid unavailable (kernel case cannot run)"; exit 1; }

extract_state1() { # $1=creator.log $2=sdl.log $3=out-prefix
  python3 - "$1" "$2" "$3" <<'PYEOF'
import collections, re, sys
creator = open(sys.argv[1], errors="replace").read()
ms = dict(re.findall(r"MARK (\S+) (\d+)", creator))
if "state1-buttons-sticks-trigger" not in ms:
    print("extract: no MARK state1 in creator log", file=sys.stderr); sys.exit(1)
t1 = int(ms["state1-buttons-sticks-trigger"])
t2 = int(ms.get("state2-motion-touch", t1 + 10**9))
axes_counter = collections.Counter()
buttons_counter = collections.Counter()
n = 0
for line in open(sys.argv[2], errors="replace"):
    m = re.search(r"SDLSAMPLE t=(\d+) axes=([-\d,]+) buttons=0x([0-9a-f]+)", line)
    if not m: continue
    t = int(m.group(1))
    if t1 <= t < t2:
        axes_counter[m.group(2)] += 1
        buttons_counter[m.group(3)] += 1
        n += 1
if n == 0:
    print("extract: no samples in state1 window", file=sys.stderr); sys.exit(1)
axes, acount = axes_counter.most_common(1)[0]
buttons, bcount = buttons_counter.most_common(1)[0]
print(f"samples_in_state1_window={n}")
print(f"axes={axes} count={acount}")
print(f"buttons=0x{buttons} count={bcount}")
open(sys.argv[3] + ".summary.txt", "w").write(f"axes={axes}\nbuttons=0x{buttons}\nsamples={n}\n")
PYEOF
}

run_kernel() {
  local W="$WORK/kernel"; mkdir -p "$W"
  env -u LD_PRELOAD P14_GO_FILE="$W/go1" P14_GO2_FILE="$W/go2" P14_STATE_HOLD_MS=25000 \
    timeout 60 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
  local C=$!
  sleep 1
  env -u LD_PRELOAD SDL_VIDEODRIVER=dummy timeout 40 "$CHECKER" "$W/go1" "$W/go2" 12000 >"$W/sdl.log" 2>&1
  local KRC=$?
  kill $C 2>/dev/null || true; wait $C 2>/dev/null || true
  [ "$KRC" -eq 0 ] || { echo "FAIL: kernel checker rc=$KRC"; tail -20 "$W/sdl.log"; return 1; }
  grep -q "SET_STATE1 ok=1" "$W/creator.log" || { echo "FAIL: kernel creator never set state1"; tail -20 "$W/creator.log"; return 1; }
  extract_state1 "$W/creator.log" "$W/sdl.log" "$W/kernel" || return 1
  cp "$W/creator.log" "$OUT/ds5sync_kernel_creator.log"
  cp "$W/sdl.log" "$OUT/ds5sync_kernel_sdl.log"
  cp "$W/kernel.summary.txt" "$OUT/ds5sync_kernel_summary.txt"
}

run_preload() {
  local W="$WORK/preload"; mkdir -p "$W/run"
  export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
  "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
  local D=$!
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
  [ -S "$VINPUT_SOCKET" ] || { echo "FAIL: broker socket"; kill $D 2>/dev/null; return 1; }
  ( for _ in $(seq 1 300); do
      "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
      grep -q "hidraw_node" "$W/devlist.json" 2>/dev/null && break
      sleep 0.05
    done ) &
  local POLL=$!
  LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    P14_DEVLIST_JSON="$W/devlist.json" P14_GO_FILE="$W/go1" P14_GO2_FILE="$W/go2" P14_STATE_HOLD_MS=25000 \
    timeout 60 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
  local C=$!
  wait $POLL 2>/dev/null || true
  LD_PRELOAD="$PRE:$UDEVLIB" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    SDL_VIDEODRIVER=dummy timeout 40 "$CHECKER" "$W/go1" "$W/go2" 12000 >"$W/sdl.log" 2>&1
  local KRC=$?
  kill $C $D 2>/dev/null || true; wait $C 2>/dev/null || true; wait $D 2>/dev/null || true
  unset XDG_RUNTIME_DIR VINPUT_SOCKET
  [ "$KRC" -eq 0 ] || { echo "FAIL: preload checker rc=$KRC"; tail -20 "$W/sdl.log"; return 1; }
  grep -q "SET_STATE1 ok=1" "$W/creator.log" || { echo "FAIL: preload creator never set state1"; tail -20 "$W/creator.log"; return 1; }
  extract_state1 "$W/creator.log" "$W/sdl.log" "$W/preload" || return 1
  cp "$W/creator.log" "$OUT/ds5sync_preload_creator.log"
  cp "$W/sdl.log" "$OUT/ds5sync_preload_sdl.log"
  cp "$W/preload.summary.txt" "$OUT/ds5sync_preload_summary.txt"
}

FAIL=0
echo "=== kernel case ==="
run_kernel || FAIL=1
echo "=== preload case ==="
run_preload || FAIL=1
if [ "$FAIL" -eq 0 ]; then
  # Compare axes/buttons exactly; sample counts legitimately differ
  # (preload creator spends ~4 s in evdev capability acquisition
  # before MARK, shrinking the in-window sample count).
  grep "^axes=" "$OUT/ds5sync_kernel_summary.txt" > "$WORK/kernel.cmp"
  grep "^buttons=" "$OUT/ds5sync_kernel_summary.txt" >> "$WORK/kernel.cmp"
  grep "^axes=" "$OUT/ds5sync_preload_summary.txt" > "$WORK/preload.cmp"
  grep "^buttons=" "$OUT/ds5sync_preload_summary.txt" >> "$WORK/preload.cmp"
  KSAMPLES=$(sed -n 's/^samples=//p' "$OUT/ds5sync_kernel_summary.txt")
  PSAMPLES=$(sed -n 's/^samples=//p' "$OUT/ds5sync_preload_summary.txt")
  if [ "${KSAMPLES:-0}" -ge 20 ] && [ "${PSAMPLES:-0}" -ge 20 ] && cmp -s "$WORK/kernel.cmp" "$WORK/preload.cmp"; then
    echo "PASS: DS5 state1 axes/buttons identical kernel vs preload (synchronized)"
    echo "kernel/preload summary: $(cat "$OUT/ds5sync_kernel_summary.txt" | tr '\n' ' ')"
  else
    echo "FAIL: DS5 state1 mismatch kernel vs preload"
    echo "kernel:  $(cat "$OUT/ds5sync_kernel_summary.txt" | tr '\n' ' ')"
    echo "preload: $(cat "$OUT/ds5sync_preload_summary.txt" | tr '\n' ' ')"
    FAIL=1
  fi
fi
exit $FAIL
