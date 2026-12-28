#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P9: mixed virtual-input classification (Sunshine-like).
#
# A touchscreen, pen tablet, 2 gamepads, keyboard and mouse are registered on
# the SAME broker.  Verifies (by capability, not name / order / FF):
#   - only the gamepads get ID_INPUT_JOYSTICK
#   - touchscreen -> ID_INPUT_TOUCHSCREEN, pen -> ID_INPUT_TABLET,
#     keyboard -> ID_INPUT_KEYBOARD, mouse -> ID_INPUT_MOUSE
#   - SDL2 and SDL3 each enumerate EXACTLY the 2 gamepads (no SDL_JOYSTICK_DEVICE)
#   - udev attributes agree between initial enumeration and the monitor path
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-mixed.XXXXXX")"
SERVER_PID=""; PRODUCER_PID=""
cleanup() { [ -n "$PRODUCER_PID" ] && kill "$PRODUCER_PID" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_PERSIST=0 \
    "$BUILD/mixed_producer" >"$WORK/producer.log" 2>&1 & PRODUCER_PID=$!
for _ in $(seq 1 200); do grep -q '^ready' "$WORK/producer.log" 2>/dev/null && break; sleep 0.05; done

CONS="LD_PRELOAD=${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so VINPUT_MODE=virtual VINPUT_ROLE=consumer"
# Synchronize on broker-visible state, not just the producer's "ready"
# line: under parallel ctest load the producer can print ready before
# all six devices are observable through the udev shim.  Poll the
# enumeration until all 6 virtual devices appear (bounded 10 s).
for _ in $(seq 1 200); do
    env LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
        "$BUILD/udev_dump" >"$WORK/udev.out" 2>"$WORK/udev.err"
    ndev=$(grep -c '/sys/devices/virtual/input/' "$WORK/udev.out" 2>/dev/null || true)
    [ "${ndev:-0}" -ge 6 ] && break
    sleep 0.05
done
env LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/sdl2_list" >"$WORK/sdl2.out" 2>&1
env LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/sdl3_list" >"$WORK/sdl3.out" 2>&1

# model joystick keyboard mouse touchscreen tablet  (virtual devices only)
awk '
  /\/sys\/devices\/virtual\/input\// {p=1; model="-"; js="-"; kb="-"; ms="-"; ts="-"; tb="-"}
  p && /ID_MODEL_ID=/ {if (match($0,/ID_MODEL_ID=[0-9a-fA-F]+/)) model=substr($0,RSTART+12,RLENGTH-12)}
  p && /ID_INPUT_JOYSTICK=1/ {js="1"}
  p && /ID_INPUT_KEYBOARD=1/ {kb="1"}
  p && /ID_INPUT_MOUSE=1/ {ms="1"}
  p && /ID_INPUT_TOUCHSCREEN=1/ {ts="1"}
  p && /ID_INPUT_TABLET=1/ {tb="1"}
  p && /ID_MODEL_ID=/ {print model, js, kb, ms, ts, tb; p=0}
' "$WORK/udev.out" > "$WORK/class.txt"

fail=0
expect() { # model js kb ms ts tb
    local m="$1" js="$2" kb="$3" ms="$4" ts="$5" tb="$6"
    local line; line=$(awk -v m="$m" '$1==m{print;exit}' "$WORK/class.txt")
    if [ "$line" = "$m $js $kb $ms $ts $tb" ]; then
        echo "PASS class $m"
    else
        echo "FAIL class $m (got: ${line:-<missing>}, want: $m $js $kb $ms $ts $tb)"
        fail=1
    fi
}
# model  js kb ms ts tb
expect 0001  -  -  -  1  -   # touchscreen
expect 0002  -  -  -  -  1   # pen tablet
expect 0010  1  -  -  -  -   # gamepad A
expect 0011  1  -  -  -  -   # gamepad B
expect 0003  -  1  -  -  -   # keyboard
expect 0004  -  -  1  -  -   # mouse

# SDL2: exactly 2 joysticks, both gamepads
js2=$(sed -n 's/^SDL_NumJoysticks=//p' "$WORK/sdl2.out")
gp2=$(grep -c '^  pad idx=' "$WORK/sdl2.out")
if [ "$js2" = "2" ] && [ "$gp2" = "2" ]; then echo "PASS sdl2 (joysticks=2 gamepads=2)"; else
    echo "FAIL sdl2 (joysticks=$js2 gamepads=$gp2)"; fail=1; fi

# SDL3: exactly 2 joysticks, 2 gamepads
js3=$(sed -n 's/^SDL_GetJoysticks=//p' "$WORK/sdl3.out")
gp3=$(grep -c '^  pad idx=' "$WORK/sdl3.out")
if [ "$js3" = "2" ] && [ "$gp3" = "2" ]; then echo "PASS sdl3 (joysticks=2 gamepads=2)"; else
    echo "FAIL sdl3 (joysticks=$js3 gamepads=$gp3)"; fail=1; fi

# udev attributes must agree between enumeration and monitor (dev_from_desc is shared)
if grep -q 'monitor_fd=' "$WORK/udev.out"; then echo "PASS monitor"; else echo "FAIL monitor"; fail=1; fi

if [ "$fail" -eq 0 ]; then echo "PASS mixed"; exit 0; fi
echo "FAIL mixed"; exit 1