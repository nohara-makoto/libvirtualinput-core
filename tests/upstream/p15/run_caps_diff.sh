#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P15 direct evdev capability comparison for all four PlayStation profiles
# (DS5 BT/USB, DS4 BT/USB): real-kernel probe logs saved in P14a vs
# libvirtualinput virtual evdev nodes dumped via ioctls under preload.
# compare_caps.py is strict: missing/extra nodes or required capability
# mismatches FAIL (only the documented FF PERIODIC omission is allowed).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
KDIR="$ROOT/tests/upstream/p14a/results"
WORK="$(mktemp -d /tmp/opencode/p15_caps.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT

[ -x "$ROOT/target/debug/vinputd" ] || { echo "FAIL: build libvirtualinput first (vinputd missing)"; exit 1; }
[ -f "$BUILD/libvinput-preload.so" ] || { echo "FAIL: libvinput-preload.so missing in $BUILD"; exit 1; }
[ -f "$LVH_LIB" ] || { echo "FAIL: libvirtualhid.a missing at $LVH_LIB (set LVH_LIB)"; exit 1; }
for p in ds5bt ds5usb ds4bt ds4usb; do
  [ -s "$KDIR/$p.log" ] || { echo "FAIL: kernel reference log missing: $KDIR/$p.log"; exit 1; }
done

python3 "$ROOT/tests/upstream/p14a/compare_caps.py" --self-test >"$WORK/selftest.log" 2>&1 \
  || { cat "$WORK/selftest.log" >&2; echo "FAIL: compare_caps self-test"; exit 1; }

PROBE="$WORK/uhid_ps_probe"
CAPS="$WORK/evdev_caps_check"
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
  || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }
gcc -O2 -Wall -Wextra -o "$CAPS" "$ROOT/tests/upstream/p14/evdev_caps_check.c" \
  || { echo "FAIL: caps checker build"; exit 1; }

PRE="$BUILD/libvinput-preload.so"
FAIL=0

for profile in ds5bt ds5usb ds4bt ds4usb; do
  W="$WORK/$profile"
  mkdir -p "$W/run"
  export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
  "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
  DPID=$!
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
  ( for _ in $(seq 1 200); do
      VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
      grep -q "Touchpad" "$W/devlist.json" 2>/dev/null && break
      sleep 0.05
    done ) &
  POLL=$!
  LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    P14_DEVLIST_JSON="$W/devlist.json" \
    timeout 30 "$PROBE" "$profile" >"$W/creator.log" 2>&1 &
  CPID=$!
  wait $POLL 2>/dev/null || true
  NODES=$(python3 - "$W/devlist.json" <<'PYEOF'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    for x in d['devices']:
        if "Controller" in x['name']:
            print(x['event_node'])
except Exception:
    pass
PYEOF
)
  : > "$W/caps.log"
  for node in $NODES; do
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
      timeout 15 "$CAPS" "$node" >>"$W/caps.log" 2>&1 || echo "caps-check failed for $node" >>"$W/caps.log"
  done
  wait $CPID; CRC=$?
  kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true
  if [ "$CRC" -ne 0 ]; then
    echo "$profile FAIL creator-rc=$CRC"
    FAIL=1
    continue
  fi
  if python3 "$ROOT/tests/upstream/p14a/compare_caps.py" "$KDIR/$profile.log" "$W/caps.log" >"$W/compare.log" 2>&1; then
    echo "$profile PASS ($(head -1 "$W/compare.log"))"
  else
    echo "$profile FAIL"
    cat "$W/compare.log" >&2
    FAIL=1
  fi
done

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p15 caps differential (all four PS profiles)"
  mkdir -p "$SCRIPT_DIR/results/caps"
  for p in ds5bt ds5usb ds4bt ds4usb; do
    cp "$WORK/$p/compare.log" "$SCRIPT_DIR/results/caps/$p.compare.log" || { echo "FAIL: evidence copy (compare $p)"; exit 1; }
  done
  for p in ds5bt ds5usb ds4bt ds4usb; do
    cp "$WORK/$p/caps.log" "$SCRIPT_DIR/results/caps/$p.caps.log" || { echo "FAIL: evidence copy (caps $p)"; exit 1; }
  done
  cp "$WORK/selftest.log" "$SCRIPT_DIR/results/caps/compare_caps_selftest.log" || { echo "FAIL: evidence copy (selftest)"; exit 1; }
  exit 0
fi
echo "FAIL: p15 caps differential (logs under $WORK)"
exit 1
