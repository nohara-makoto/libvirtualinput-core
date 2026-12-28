#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P2: SDL2 enumeration and input.
set -uo pipefail
# SDL2 auto-enumeration uses libudev via a full-path dlopen of the real
# libudev, so the udev shim cannot intercept it without /dev/input.  The
# supported way to use a virtual pad without /dev/input is SDL_JOYSTICK_DEVICE
# (the evdev device itself is fully SDL-compatible).  Auto-enumeration remains a
# documented limitation (docs/p2-sdl-enumeration.md).

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-sdl.XXXXXX")"
SERVER_PID=""
PRODUCER_PID=""

cleanup() {
    [ -n "$PRODUCER_PID" ] && kill "$PRODUCER_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

export XDG_RUNTIME_DIR="$WORK/run"
mkdir -m 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"

"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 100); do
    [ -S "$VINPUT_SOCKET" ] && break
    sleep 0.05
done

"$BUILD/producer" 400 >"$WORK/producer.log" 2>&1 &
PRODUCER_PID=$!
for _ in $(seq 1 100); do
    grep -q '^ready ' "$WORK/producer.log" 2>/dev/null && break
    sleep 0.05
done

LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    SDL_JOYSTICK_DEVICE=/dev/input/event1000 \
    "$BUILD/sdl_test" >"$WORK/out" 2>"$WORK/err"
rc=$?
cat "$WORK/out"
cat "$WORK/err" >&2
if [ "$rc" -eq 0 ] && grep -q 'sdl ok' "$WORK/out"; then
    echo "PASS sdl"
    exit 0
fi
echo "FAIL sdl"
exit 1