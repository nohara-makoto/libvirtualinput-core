#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P11 FF timeline measurement (unmodified libvirtualhid + standard SDL2 API).
#   SDL rumble (CLOCK_MONOTONIC) -> FF_RUMBLE -> vinputd -> UHID_OUTPUT 0x10
#     -> unmodified libvirtualhid feedback callback ("rumble <lo> <hi>")
# Saves both logs and prints them.  This is a MEASUREMENT (no coefficient
# change); kernel-compat evaluation is separate (docs/p11-ff-rumble-audit.md).
# Requires VINPUT_LVH_ADAPTER (build with tests/upstream/build_libvirtualhid.sh).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
ADAPTER="${VINPUT_LVH_ADAPTER:-}"
if [ -z "$ADAPTER" ] || [ ! -x "$ADAPTER" ]; then
    echo "SKIP p11_ff_timeline (set VINPUT_LVH_ADAPTER)"; exit 77
fi
W="${P11_FF_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/vinput-fftl.XXXXXX")}"
mkdir -p "$W"
SERVER_PID=""; PROD=""
cleanup() { local rc=$?; [ -n "$PROD" ] && kill "$PROD" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$W/run"; mkdir -m700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
unset SDL_JOYSTICK_DEVICE
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
UDEV="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so"
LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
  script -q -e -c "$ADAPTER --profile switch --hold-seconds 60" /dev/null 2>&1 | \
  while IFS= read -r line; do printf '%s %s\n' "$(date +%s%3N)" "$line"; done >"$W/adapter.log" & PROD=$!
for _ in $(seq 1 400); do grep -q 'Holding' "$W/adapter.log" 2>/dev/null && break; sleep 0.05; done
env LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
  "$BUILD/sdl_rumble_timeline" >"$W/timeline.out" 2>&1
echo "=== TIMELINE (SDL side, CLOCK_MONOTONIC ms) ==="; cat "$W/timeline.out"
echo "=== ADAPTER (libvirtualhid callback: rumble lo hi) ==="; grep -E "rumble" "$W/adapter.log"
echo "logs: $W"
# Measurement completed if both logs exist and timeline has CALL lines.
grep -q '^CALL' "$W/timeline.out" && grep -q 'rumble' "$W/adapter.log"