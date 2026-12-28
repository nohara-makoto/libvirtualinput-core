#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P16a SDL HIDAPI investigation on real-kernel UHID devices:
# DS5 (libvirtualhid probe) and Switch Pro (vendor packer producer)
# with SDL HIDAPI enabled vs disabled (evdev backend), plus an SDL2
# hotplug observation. Records which backend claims the device
# (strace evidence for the HIDAPI-on runs).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
WORK="$(mktemp -d /tmp/opencode/p16a_hidapi.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT
mkdir -p "$SCRIPT_DIR/results/hidapi"
{
  echo "kernel: $(uname -r)"
  echo "sdl2: $(pkg-config --modversion sdl2 2>/dev/null)"
  echo "sdl3: $(pkg-config --modversion sdl3 2>/dev/null)"
} | tee "$SCRIPT_DIR/results/hidapi/versions.txt"

PROBE="$WORK/uhid_ps_probe"
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$PROBE" >"$WORK/probe_build.log" 2>&1 \
  || { cat "$WORK/probe_build.log" >&2; echo "FAIL: probe build"; exit 1; }
gcc -O2 -Wall $(pkg-config --cflags sdl2) "$ROOT/tests/upstream/p14/sdl_ps_check.c" -o "$WORK/sdl2_check" $(pkg-config --libs sdl2) >"$WORK/sdl2_build.log" 2>&1 \
  || { cat "$WORK/sdl2_build.log" >&2; echo "FAIL: sdl2 checker build"; exit 1; }
gcc -O2 -Wall $(pkg-config --cflags sdl3) "$ROOT/tests/upstream/p14/sdl3_ps_check.c" -o "$WORK/sdl3_check" $(pkg-config --libs sdl3) >"$WORK/sdl3_build.log" 2>&1 \
  || { cat "$WORK/sdl3_build.log" >&2; echo "FAIL: sdl3 checker build"; exit 1; }
gcc -O2 -Wall $(pkg-config --cflags sdl2) "$SCRIPT_DIR/sdl_hotplug_kernel.c" -o "$WORK/sdl_hotplug" $(pkg-config --libs sdl2) >"$WORK/hotplug_build.log" 2>&1 \
  || { cat "$WORK/hotplug_build.log" >&2; echo "FAIL: hotplug checker build"; exit 1; }
[ -x "$BUILD/uhid_switch_producer" ] || { echo "FAIL: build uhid_switch_producer first"; exit 1; }

wait_hidraw() { # $1=uniq
  for _ in $(seq 1 150); do
    for f in /sys/class/hidraw/hidraw*/device/uevent; do
      [ -e "$f" ] && grep -q "HID_UNIQ=$1" "$f" 2>/dev/null && return 0
    done
    sleep 0.1
  done
  return 1
}

run_case() { # $1=label $2=cmd... (env assignments already in cmd)
  local label="$1"; shift
  echo "=== $label ==="
  timeout 40 "$@" > "$SCRIPT_DIR/results/hidapi/$label.log" 2>&1
  echo "[$label] rc=$?"
  head -20 "$SCRIPT_DIR/results/hidapi/$label.log"
}

FAIL=0

# --- DS5 scenario (probe holds state1 for 60s) ---
W="$WORK/ds5"; mkdir -p "$W"
env -u LD_PRELOAD P14_STATE_HOLD_MS=60000 timeout 120 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
CPID=$!
wait_hidraw 02:00:00:00:00:07 || { echo "FAIL: ds5 hidraw not found"; FAIL=1; }
sleep 1
run_case ds5_sdl2_hidapi_on env -u LD_PRELOAD strace -f -e trace=openat,ioctl -o "$W/sdl2_on.strace" timeout 25 "$WORK/sdl2_check"
grep -oE "openat\([^)]*\"/dev/hidraw[0-9]+\"" "$W/sdl2_on.strace" | sort -u > "$SCRIPT_DIR/results/hidapi/ds5_sdl2_hidapi_on.hidraw-opens.txt" || true
grep -E "HIDIOCGFEATURE|0xc0444807|0xc0404807" "$W/sdl2_on.strace" > "$SCRIPT_DIR/results/hidapi/ds5_sdl2_hidapi_on.feature-ioctls.txt" || true
run_case ds5_sdl2_hidapi_off env -u LD_PRELOAD SDL_JOYSTICK_HIDAPI=0 timeout 25 "$WORK/sdl2_check"
run_case ds5_sdl3_hidapi_on env -u LD_PRELOAD strace -f -e trace=openat,ioctl -o "$W/sdl3_on.strace" timeout 25 "$WORK/sdl3_check"
grep -oE "openat\([^)]*\"/dev/hidraw[0-9]+\"" "$W/sdl3_on.strace" | sort -u > "$SCRIPT_DIR/results/hidapi/ds5_sdl3_hidapi_on.hidraw-opens.txt" || true
run_case ds5_sdl3_hidapi_off env -u LD_PRELOAD SDL_JOYSTICK_HIDAPI=0 timeout 25 "$WORK/sdl3_check"
kill $CPID 2>/dev/null || true; wait $CPID 2>/dev/null || true
cp "$W/creator.log" "$SCRIPT_DIR/results/hidapi/ds5.creator.log" || { echo "FAIL: evidence copy ds5 creator"; FAIL=1; }

# --- Switch Pro scenario ---
W="$WORK/switch"; mkdir -p "$W"
env -u LD_PRELOAD timeout 120 "$BUILD/uhid_switch_producer" hidapiref1 >"$W/creator.log" 2>&1 &
CPID=$!
wait_hidraw hidapiref1 || { echo "FAIL: switch hidraw not found"; FAIL=1; }
sleep 1
run_case switch_sdl2_hidapi_on env -u LD_PRELOAD timeout 25 "$WORK/sdl2_check"
run_case switch_sdl2_hidapi_off env -u LD_PRELOAD SDL_JOYSTICK_HIDAPI=0 timeout 25 "$WORK/sdl2_check"
kill $CPID 2>/dev/null || true; wait $CPID 2>/dev/null || true
cp "$W/creator.log" "$SCRIPT_DIR/results/hidapi/switch.creator.log" || { echo "FAIL: evidence copy switch creator"; FAIL=1; }

# --- Hotplug: SDL2 starts before the DS5 device appears ---
W="$WORK/hotplug"; mkdir -p "$W"
timeout 40 "$WORK/sdl_hotplug" >"$W/hotplug.log" 2>&1 &
KP=$!
sleep 3
env -u LD_PRELOAD P14_STATE_HOLD_MS=30000 timeout 60 "$PROBE" ds5bt >"$W/creator.log" 2>&1 &
CPID=$!
wait $KP; KRC=$?
echo "[hotplug] checker-rc=$KRC"
cp "$W/hotplug.log" "$SCRIPT_DIR/results/hidapi/hotplug.log" || { echo "FAIL: evidence copy hotplug"; FAIL=1; }
cat "$W/hotplug.log"
kill $CPID 2>/dev/null || true; wait $CPID 2>/dev/null || true
[ "$KRC" -eq 0 ] || FAIL=1

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p16a SDL HIDAPI investigation runs completed"
  exit 0
fi
echo "FAIL: p16a HIDAPI investigation (logs under $WORK)"
exit 1
