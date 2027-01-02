#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P9: SDL2 auto-enumeration hotplug + multiple pads (no SDL_JOYSTICK_DEVICE).
#
# Required fixture: a rootless isolated environment with NO pre-existing input
# enumeration condition/device (so the initial SDL pad scan is 0).  The test
# then hotplugs two virtual pads.  If the normal host environment has
# pre-existing pads/devices, this test is environment-dependent; set
# P9_SDL_HOTPLUG_ALLOW_SKIP=1 to emit an explicit SKIP reason (exit 77)
# instead of a false failure.  Do not treat that SKIP as PASS.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
if [ "${P9_SDL_HOTPLUG_ALLOW_SKIP:-0}" = "1" ]; then
  echo "SKIP p9_sdl_hotplug: isolated rootless fixture without pre-existing input enumeration condition/device not provided"
  exit 77
fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-sdl-hotplug.XXXXXX")"
SERVER_PID=""
cleanup() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" \
    VINPUT_MODE=virtual VINPUT_ROLE=both \
    "$BUILD/sdl_hotplug_test" >"$WORK/out" 2>"$WORK/err"
rc=$?; cat "$WORK/out"; cat "$WORK/err" >&2
if [ "$rc" -eq 0 ] && grep -q 'hotplug ok' "$WORK/out"; then echo "PASS sdl-hotplug"; exit 0; fi
echo "FAIL sdl-hotplug"; exit 1