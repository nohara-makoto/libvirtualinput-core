#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P9: SDL2 *auto-enumeration* of the virtual pad (no SDL_JOYSTICK_DEVICE).
#
# SDL2 resolves libudev through the global dynamic-symbol scope first
# (SDL_UDEV_load_syms -> dlsym(RTLD_DEFAULT, ...)).  When libvinput-udev.so is
# preloaded, its udev_* symbols are globally visible, so SDL uses the shim and
# never dlopens the real libudev.  The virtual pad must therefore appear with
# no SDL_JOYSTICK_DEVICE and no real /dev/input.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-sdl-auto.XXXXXX")"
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

# Both interposers preloaded; no SDL_JOYSTICK_DEVICE.  Auto-enumeration only.
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" \
    VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/sdl_test" >"$WORK/out" 2>"$WORK/err"
rc=$?
cat "$WORK/out"
cat "$WORK/err" >&2
if [ "$rc" -eq 0 ] && grep -q 'sdl ok' "$WORK/out"; then
    echo "PASS sdl-auto"
    exit 0
fi
echo "FAIL sdl-auto"
exit 1