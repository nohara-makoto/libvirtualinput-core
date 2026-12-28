#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3d: Switch Pro 0x30 -> Gamepad + Motion Sensor via SDL2.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
source "$HERE/_broker_guard.sh"
vinput_ensure_broker "$ROOT" || { echo "FAIL setup: broker build"; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-switchpro.XXXXXX")"
SERVER_PID=""; PROD=""; PROD2=""
cleanup() { local rc=$?; [ -n "$PROD2" ] && kill "$PROD2" 2>/dev/null || true; [ -n "$PROD" ] && kill "$PROD" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; if [ "$rc" -ne 0 ]; then echo "logs kept: $WORK"; else rm -rf "$WORK"; fi; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
unset SDL_JOYSTICK_DEVICE
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
ready=0; for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL setup: daemon not ready"; exit 1; }

PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
UDEV="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so"

VINPUT_SOCKET="$VINPUT_SOCKET" VINPUT_ROLE=producer LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_switch_producer" switchpro-test >"$WORK/prod.log" 2>&1 & PROD=$!
ready=0; for _ in $(seq 1 400); do grep -q '^ready' "$WORK/prod.log" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL setup: producer not ready"; cat "$WORK/prod.log" >&2; exit 1; }

# Two UHID sessions with distinct UNIQ must stay separate (2 controllers).
VINPUT_SOCKET="$VINPUT_SOCKET" VINPUT_ROLE=producer LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_switch_producer" switchpro-test2 >"$WORK/prod2.log" 2>&1 & PROD2=$!
ready=0; for _ in $(seq 1 400); do grep -q '^ready' "$WORK/prod2.log" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL setup: producer2 not ready"; cat "$WORK/prod2.log" >&2; exit 1; }
env LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$BUILD/switch_pro_sdl_test" count >"$WORK/count.out" 2>&1
rc=$?; cat "$WORK/count.out"
if [ "$rc" -eq 0 ] && grep -q 'count=2' "$WORK/count.out"; then echo "PASS s2-session-sep"; else echo "FAIL s2-session-sep"; exit 1; fi
kill "$PROD2" 2>/dev/null; wait "$PROD2" 2>/dev/null; PROD2=""

env LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$BUILD/switch_pro_sdl_test" >"$WORK/out" 2>&1
rc=$?
cat "$WORK/out"

# FF roundtrip: rumble request -> UHID_OUTPUT 0x10 -> producer decode.
env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$BUILD/motion_ff_play" "Switch Pro" >"$WORK/ff.out" 2>&1
frc=$?; cat "$WORK/ff.out"
if [ "$frc" -eq 0 ] && grep -q 'ff play ok' "$WORK/ff.out" && grep -q '^rumble ' "$WORK/prod.log"; then
    echo "PASS switch-pro-ff"
else
    echo "FAIL switch-pro-ff"; rc=1
fi

# SDL3 standard API (only if the SDL3 test binary was built).
if [ -x "$BUILD/switch_pro_sdl3_test" ]; then
    env LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
        "$BUILD/switch_pro_sdl3_test" >"$WORK/out3" 2>&1
    r3=$?; cat "$WORK/out3"
    if [ "$r3" -eq 0 ] && grep -q 'switch pro sdl3 ok' "$WORK/out3"; then echo "PASS switch-pro-sdl3"; else echo "FAIL switch-pro-sdl3"; rc=1; fi
fi

if [ "$rc" -eq 0 ] && grep -q 'switch pro ok' "$WORK/out" \
   && grep -q 'subcmd 0x02' "$WORK/prod.log" && grep -q 'subcmd 0x40' "$WORK/prod.log"; then
    echo "PASS switch-pro (init handshake)"; exit 0
fi
echo "FAIL switch-pro"; exit 1