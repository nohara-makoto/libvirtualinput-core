#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P16b hidraw differential: same checker + same libvirtualhid profiles on
# the real kernel vs libvirtualinput preload. Compares descriptor/info/
# feature/write behaviour (compare_hidraw.py). Profiles: DS5 BT/USB,
# DS4 BT/USB, Switch Pro.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
WORK="$(mktemp -d /tmp/opencode/p16b_hidrawdiff.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT
mkdir -p "$SCRIPT_DIR/results/diff"
echo "kernel: $(uname -r)" > "$WORK/kernel.txt"

[ -f "$LVH_LIB" ] || { echo "FAIL: libvirtualhid.a missing at $LVH_LIB"; exit 1; }
[ -x "$BUILD/uhid_switch_producer" ] || { echo "FAIL: build uhid_switch_producer first"; exit 1; }

PROBE="$WORK/uhid_ps_probe"
CHECK="$WORK/hidraw_ref_check"
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
  || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }
gcc -O2 -Wall -Wextra -o "$CHECK" "$SCRIPT_DIR/../p16a/hidraw_ref_check.c" \
  || { echo "FAIL: checker build"; exit 1; }
python3 "$SCRIPT_DIR/compare_hidraw.py" "$WORK/nope" "$WORK/nope" >/dev/null 2>&1
[ "$?" -eq 1 ] || { echo "FAIL: compare_hidraw self-check"; exit 1; }

PRE="$BUILD/libvinput-preload.so"
UDEVLIB="$BUILD/libvinput-udev.so"
[ -f "$UDEVLIB" ] || { echo "FAIL: libvinput-udev.so missing in $BUILD"; exit 1; }

run_kernel() { # $1=scen $2=uniq $3=ids $4=profile-arg
  local scen="$1"
  local W="$WORK/kernel_$scen"
  mkdir -p "$W"
  local CPID=""
  if [ "$scen" = switch ]; then
    env -u LD_PRELOAD timeout 150 "$BUILD/uhid_switch_producer" "$2" >"$W/creator.log" 2>&1 &
    CPID=$!
  else
    env -u LD_PRELOAD P14_STATE_HOLD_MS=25000 timeout 150 "$PROBE" "$scen" >"$W/creator.log" 2>&1 &
    CPID=$!
  fi
  timeout 140 "$CHECK" "$2" "$3" "$4" "$W/delete-now" >"$W/check.log" 2>&1 &
  local KP=$!
  for _ in $(seq 1 600); do
    [ -e "$W/delete-now" ] && break
    kill -0 $KP 2>/dev/null || break
    sleep 0.1
  done
  kill $CPID 2>/dev/null || true
  wait $CPID 2>/dev/null || true
  wait $KP; local krc=$?
  echo "[kernel/$scen] checker-rc=$krc"
  [ "$krc" -eq 0 ]
}

run_preload() { # $1=scen $2=uniq $3=ids $4=profile-arg
  local scen="$1"
  local W="$WORK/preload_$scen"
  mkdir -p "$W/run"
  export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
  "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
  local DPID=$!
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
  ( for _ in $(seq 1 300); do
      VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
      grep -q "hidraw_node" "$W/devlist.json" 2>/dev/null && break
      sleep 0.05
    done ) &
  local POLL=$!
  local CPID=""
  if [ "$scen" = switch ]; then
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
      timeout 150 "$BUILD/uhid_switch_producer" "$2" >"$W/creator.log" 2>&1 &
    CPID=$!
  else
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
      P14_DEVLIST_JSON="$W/devlist.json" P14_STATE_HOLD_MS=25000 \
      timeout 150 "$PROBE" "$scen" >"$W/creator.log" 2>&1 &
    CPID=$!
  fi
  wait $POLL 2>/dev/null || true
  local NODE
  NODE=$(python3 - "$W/devlist.json" <<'PYEOF'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    for x in d['devices']:
        if x.get('hidraw_node'):
            print(x['hidraw_node'])
            break
except Exception:
    pass
PYEOF
)
  if [ -z "$NODE" ]; then
    echo "[preload/$scen] FAIL: no hidraw_node in devlist"
    kill $CPID 2>/dev/null || true; kill $DPID 2>/dev/null || true
    return 1
  fi
  LD_PRELOAD="$PRE:$UDEVLIB" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    HIDRAW_NODE="$NODE" timeout 140 "$CHECK" "$2" "$3" "$4" "$W/delete-now" >"$W/check.log" 2>&1 &
  local KP=$!
  for _ in $(seq 1 600); do
    [ -e "$W/delete-now" ] && break
    kill -0 $KP 2>/dev/null || break
    sleep 0.1
  done
  kill $CPID 2>/dev/null || true
  wait $CPID 2>/dev/null || true
  wait $KP; local krc=$?
  kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true
  echo "[preload/$scen] checker-rc=$krc node=$NODE"
  [ "$krc" -eq 0 ]
}

FAIL=0
run_kernel ds5bt 02:00:00:00:00:07 054c:0ce6:5 ds5bt || FAIL=1
run_preload ds5bt 02:00:00:00:00:07 054c:0ce6:5 ds5bt || FAIL=1
run_kernel ds5usb 02:00:00:00:00:07 054c:0ce6:3 ds5bt || FAIL=1
run_preload ds5usb 02:00:00:00:00:07 054c:0ce6:3 ds5bt || FAIL=1
run_kernel ds4bt 02:00:00:00:00:07 054c:05c4:5 ds4bt || FAIL=1
run_preload ds4bt 02:00:00:00:00:07 054c:05c4:5 ds4bt || FAIL=1
run_kernel ds4usb 02:00:00:00:00:07 054c:05c4:3 ds4bt || FAIL=1
run_preload ds4usb 02:00:00:00:00:07 054c:05c4:3 ds4bt || FAIL=1
run_kernel switch hidrawref1 057e:2009:5 switch || FAIL=1
run_preload switch hidrawref1 057e:2009:5 switch || FAIL=1

if [ "$FAIL" -eq 0 ]; then
  for scen in ds5bt ds5usb ds4bt ds4usb switch; do
    if python3 "$SCRIPT_DIR/compare_hidraw.py" "$WORK/kernel_${scen}/check.log" "$WORK/preload_${scen}/check.log" \
        > "$WORK/compare_${scen}.log" 2>&1; then
      echo "$scen PASS"
    else
      echo "$scen FAIL"
      cat "$WORK/compare_${scen}.log" >&2
      FAIL=1
    fi
  done
fi

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p16b hidraw differential (ds5bt/ds5usb/ds4bt/ds4usb/switch)"
  for scen in ds5bt ds5usb ds4bt ds4usb switch; do
    cp "$WORK/kernel_${scen}/check.log" "$SCRIPT_DIR/results/diff/$scen.kernel.log" || { echo "FAIL: evidence copy $scen kernel"; exit 1; }
    cp "$WORK/preload_${scen}/check.log" "$SCRIPT_DIR/results/diff/$scen.preload.log" || { echo "FAIL: evidence copy $scen preload"; exit 1; }
    cp "$WORK/compare_${scen}.log" "$SCRIPT_DIR/results/diff/$scen.compare.log" || { echo "FAIL: evidence copy $scen compare"; exit 1; }
    cp "$WORK/preload_${scen}/creator.log" "$SCRIPT_DIR/results/diff/$scen.preload.creator.log" || { echo "FAIL: evidence copy $scen creator"; exit 1; }
  done
  exit 0
fi
echo "FAIL: p16b hidraw differential (logs under $WORK)"
exit 1
