#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P16b M5: i386 hidraw ABI check. Builds the i386 preload/udev shim and an
# i386 hidraw checker, runs it under preload against the DS5 virtual
# device, and compares the stable fields with the amd64 preload run.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
BUILD32="${VINPUT_BUILD_DIR32:-$ROOT/build32}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
WORK="$(mktemp -d /tmp/opencode/p16b_i386.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT
mkdir -p "$SCRIPT_DIR/results/policy"

cmake --build "$BUILD32" --target vinput_preload vinput_udev -j4 >"$WORK/build32.log" 2>&1 \
  || { cat "$WORK/build32.log" >&2; echo "FAIL: i386 build"; exit 1; }
file "$BUILD32/libvinput-preload.so"
gcc -m32 -O2 -Wall -o "$WORK/hidraw_ref_check32" "$SCRIPT_DIR/../p16a/hidraw_ref_check.c" \
  || { echo "FAIL: i386 checker build"; exit 1; }

PROBE="$WORK/uhid_ps_probe"
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
  || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }

export XDG_RUNTIME_DIR="$WORK/run" VINPUT_SOCKET="$WORK/run/control.sock"
mkdir -p -m700 "$XDG_RUNTIME_DIR"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
DPID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
( for _ in $(seq 1 300); do
    VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$WORK/devlist.json" 2>/dev/null || true
    grep -q "hidraw_node" "$WORK/devlist.json" 2>/dev/null && break
    sleep 0.05
  done ) &
POLL=$!
PRE="$BUILD/libvinput-preload.so"
LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
  P14_DEVLIST_JSON="$WORK/devlist.json" P14_STATE_HOLD_MS=30000 \
  timeout 90 "$PROBE" ds5bt >"$WORK/creator.log" 2>&1 &
CPID=$!
wait $POLL 2>/dev/null || true
NODE=$(python3 -c "
import json
d=json.load(open('$WORK/devlist.json'))
print([x['hidraw_node'] for x in d['devices'] if x.get('hidraw_node')][0])")
echo "node=$NODE"
PRE32="$BUILD32/libvinput-preload.so"
UDEV32="$BUILD32/libvinput-udev.so"
LD_PRELOAD="$PRE32:$UDEV32" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
  HIDRAW_NODE="$NODE" timeout 60 "$WORK/hidraw_ref_check32" 02:00:00:00:00:07 054c:0ce6:5 ds5bt "$WORK/delete-now" >"$WORK/check32.log" 2>&1 &
KP=$!
for _ in $(seq 1 400); do
  [ -e "$WORK/delete-now" ] && break
  kill -0 $KP 2>/dev/null || break
  sleep 0.1
done
kill $CPID 2>/dev/null || true
wait $CPID 2>/dev/null || true
wait $KP; KRC=$?
kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true
echo "i386 checker-rc=$KRC"
grep -E "rdescsize|rawinfo|feature-get id=0x05|write-output" "$WORK/check32.log" | head -6
cp "$WORK/check32.log" "$SCRIPT_DIR/results/policy/i386_ds5bt.log" || { echo "FAIL: evidence copy"; exit 1; }
if [ "$KRC" -ne 0 ]; then
  echo "FAIL: i386 hidraw checker rc=$KRC (logs under $WORK)"
  exit 1
fi
if python3 "$SCRIPT_DIR/compare_hidraw.py" "$SCRIPT_DIR/results/diff/ds5bt.preload.log" "$WORK/check32.log" >"$WORK/cmp.log" 2>&1; then
  echo "PASS: p16b i386 hidraw ABI (matches amd64 preload fields)"
  exit 0
fi
cat "$WORK/cmp.log" >&2
echo "FAIL: i386 hidraw ABI comparison (logs under $WORK)"
exit 1
