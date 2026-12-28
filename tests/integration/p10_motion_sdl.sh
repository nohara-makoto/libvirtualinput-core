#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 2: synthetic motion sensor via SDL2/SDL3 standard sensor API.
# Isolated broker + producer; VINPUT_REAL_INPUT=deny; SDL_JOYSTICK_DEVICE unset.
# Keeps diagnostic logs on failure.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-motion.XXXXXX")"
SERVER_PID=""; PRODUCER_PID=""
cleanup() { local rc=$?; [ -n "$PRODUCER_PID" ] && kill "$PRODUCER_PID" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; if [ "$rc" -ne 0 ]; then echo "logs kept: $WORK"; else rm -rf "$WORK"; fi; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
unset SDL_JOYSTICK_DEVICE
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
ready=0; for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL setup: daemon socket not ready"; exit 1; }
VINPUT_SOCKET="$VINPUT_SOCKET" VINPUT_ROLE=producer "$BUILD/motion_producer" >"$WORK/producer.log" 2>&1 & PRODUCER_PID=$!
ready=0; for _ in $(seq 1 400); do grep -q '^ready ' "$WORK/producer.log" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL setup: producer not ready"; cat "$WORK/producer.log" >&2; exit 1; }

PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
UDEV="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so"
fail=0
run() { local name="$1" pat="$2" log="$3" ld="$4"; shift 4
    env LD_PRELOAD="$ld" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny "$@" >"$log" 2>&1
    local rc=$?
    if [ "$rc" -eq 0 ] && grep -q "$pat" "$log"; then echo "PASS $name"; else echo "FAIL $name"; sed 's/^/    /' "$log"; fail=1; fi
}
run "sdl2-A" "motion ok" "$WORK/a2.out" "$PRE" "$BUILD/motion_test"
run "sdl3-A" "motion ok" "$WORK/a3.out" "$PRE" "$BUILD/motion_test3"
run "sdl2-B" "motion ok" "$WORK/b2.out" "$UDEV" "$BUILD/motion_test"
run "sdl3-B" "motion ok" "$WORK/b3.out" "$UDEV" "$BUILD/motion_test3"
env LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny "$BUILD/udev_dump" >"$WORK/udev.out" 2>&1
if grep -q 'ID_INPUT_ACCELEROMETER=1' "$WORK/udev.out"; then echo "PASS udev-accel"; else echo "FAIL udev-accel"; fail=1; fi

if [ "$fail" -eq 0 ]; then echo "PASS motion"; exit 0; fi
echo "FAIL motion"; exit 1