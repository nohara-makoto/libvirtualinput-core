#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3f: unmodified libvirtualhid (PR #114) end-to-end.
#
#   libvirtualhid gamepad_adapter (switch profile)
#     -> LD_PRELOAD -> virtual /dev/uhid -> vinputd
#     -> Gamepad + Motion Sensor evdev -> SDL2
#   SDL rumble -> FF_RUMBLE -> vinputd -> formal UHID_OUTPUT 0x10
#     -> unmodified libvirtualhid feedback callback ("rumble <lo> <hi>")
#
# Requires a prebuilt adapter (VINPUT_LVH_ADAPTER) or builds it via
# tests/upstream/build_libvirtualhid.sh.  Skips (environment) if neither the
# adapter nor network/build is available -- this is an environment dependency,
# not a PASS.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
source "$HERE/../integration/_broker_guard.sh"
vinput_ensure_broker "$ROOT" || { echo "FAIL setup: broker build"; exit 1; }
ADAPTER="${VINPUT_LVH_ADAPTER:-}"
if [ -z "$ADAPTER" ] || [ ! -x "$ADAPTER" ]; then
    echo "SKIP stage3f (set VINPUT_LVH_ADAPTER; build with tests/upstream/build_libvirtualhid.sh)"; exit 77
fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-stage3f.XXXXXX")"
SERVER_PID=""; PROD=""
cleanup() { local rc=$?; [ -n "$PROD" ] && kill "$PROD" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; if [ "$rc" -ne 0 ]; then echo "logs kept: $WORK"; else rm -rf "$WORK"; fi; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
unset SDL_JOYSTICK_DEVICE
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
UDEV="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so"
fail=0

# Forward: unmodified libvirtualhid -> virtual UHID -> evdev -> SDL2.
LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    script -q -e -c "$ADAPTER --profile switch --hold-seconds 30" /dev/null >"$WORK/adapter.log" 2>&1 & PROD=$!
ready=0; for _ in $(seq 1 400); do grep -q 'Holding' "$WORK/adapter.log" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL stage3f setup: adapter not ready"; cat "$WORK/adapter.log" >&2; exit 1; }
env LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$BUILD/switch_pro_sdl_test" adapter >"$WORK/sdl.out" 2>&1
rc=$?; cat "$WORK/sdl.out"
if [ "$rc" -eq 0 ] && grep -q 'switch pro ok' "$WORK/sdl.out"; then echo "PASS stage3f-forward"; else echo "FAIL stage3f-forward"; fail=1; fi

# 2) SDL standard rumble -> FF -> UHID_OUTPUT 0x10 -> adapter callback.
env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$BUILD/sdl_rumble_test" >"$WORK/ff.out" 2>&1
rc=$?; cat "$WORK/ff.out"
# Ordered check: a non-zero rumble first, then a zero rumble (not mere presence).
if [ "$rc" -eq 0 ] && grep -q 'rumble ok' "$WORK/ff.out" \
   && awk '/^rumble /{ if($2+0>0||$3+0>0) nz=1; else if(nz) z=1 } END{ exit (nz&&z)?0:1 }' "$WORK/adapter.log"; then
    echo "PASS stage3f-reverse"
else
    echo "FAIL stage3f-reverse"; fail=1
fi

[ "$fail" -eq 0 ] && exit 0
exit 1