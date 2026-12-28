#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P16a hidraw reference test on the real kernel: create UHID devices
# (DS5 BT / DS4 BT via libvirtualhid probe, Switch Pro via the vendor
# packer producer) and dump hidraw behaviour with hidraw_ref_check.
# No physical hardware is involved; everything goes through /dev/uhid.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
WORK="$(mktemp -d /tmp/opencode/p16a_hidraw.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT
mkdir -p "$SCRIPT_DIR/results"
echo "kernel: $(uname -r) $(uname -m)" | tee "$WORK/kernel.txt"

[ -f "$LVH_LIB" ] || { echo "FAIL: libvirtualhid.a missing at $LVH_LIB"; exit 1; }
[ -x "$BUILD/uhid_switch_producer" ] || { echo "FAIL: build uhid_switch_producer first"; exit 1; }

PROBE="$WORK/uhid_ps_probe"
CHECK="$WORK/hidraw_ref_check"
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
  || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }
gcc -O2 -Wall -Wextra -o "$CHECK" "$SCRIPT_DIR/hidraw_ref_check.c" \
  || { echo "FAIL: checker build"; exit 1; }

run_scen() {
  local scen="$1" uniq="$2" ids="$3"
  local W="$WORK/$scen"
  mkdir -p "$W"
  local CPID=""
  if [ "$scen" = switch ]; then
    env -u LD_PRELOAD timeout 90 "$BUILD/uhid_switch_producer" "$uniq" >"$W/creator.log" 2>&1 &
    CPID=$!
  else
    env -u LD_PRELOAD P14_STATE_HOLD_MS=25000 timeout 90 "$PROBE" "$scen" >"$W/creator.log" 2>&1 &
    CPID=$!
  fi
  timeout 80 "$CHECK" "$uniq" "$ids" "$scen" "$W/delete-now" >"$W/check.log" 2>&1 &
  local KP=$!
  for _ in $(seq 1 400); do
    [ -e "$W/delete-now" ] && break
    kill -0 $KP 2>/dev/null || break
    sleep 0.1
  done
  kill $CPID 2>/dev/null || true
  wait $CPID 2>/dev/null; local crc=$?
  wait $KP; local krc=$?
  echo "[$scen] creator-rc=$crc checker-rc=$krc"
  cp "$W/check.log" "$SCRIPT_DIR/results/$scen.log" || { echo "FAIL: evidence copy $scen"; return 1; }
  cp "$W/creator.log" "$SCRIPT_DIR/results/$scen.creator.log" || { echo "FAIL: evidence copy $scen creator"; return 1; }
  grep -q "HIDRAW rdescsize rc=0" "$W/check.log" || { echo "FAIL: $scen no descriptor size"; return 1; }
  grep -q "HIDRAW device-node-gone=1" "$W/check.log" || { echo "FAIL: $scen node not removed"; return 1; }
  grep -q "HIDRAW after-delete" "$W/check.log" || { echo "FAIL: $scen no after-delete behaviour"; return 1; }
  return 0
}

FAIL=0
run_scen ds5bt 02:00:00:00:00:07 054c:0ce6:5 || FAIL=1
run_scen ds4bt 02:00:00:00:00:07 054c:05c4:5 || FAIL=1
run_scen switch hidrawref1 057e:2009:5 || FAIL=1

cp "$WORK/kernel.txt" "$SCRIPT_DIR/results/kernel.txt" || { echo "FAIL: evidence copy kernel"; exit 1; }
if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p16a hidraw reference (ds5bt, ds4bt, switch)"
  exit 0
fi
echo "FAIL: p16a hidraw reference (logs under $WORK)"
exit 1
