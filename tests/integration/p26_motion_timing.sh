#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Stage 26: time-varying IMU (SP_VARY) reaches SDL consumers on both
# backends; single-shot/constant sources are change-gated upstream of
# the broker (see docs/stage26-motion.md).  Also checks FF coexistence.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
source "$HERE/_broker_guard.sh"
vinput_ensure_broker "$ROOT" || { echo "FAIL setup: broker build"; exit 1; }
[ -x "$BUILD/motion_vary_test" ] || { echo "FAIL setup: motion_vary_test missing"; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-p26motion.XXXXXX")"
SERVER_PID=""; PROD=""
cleanup() { local rc=$?; [ -n "$PROD" ] && kill "$PROD" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; if [ "$rc" -ne 0 ]; then echo "logs kept: $WORK"; else rm -rf "$WORK"; fi; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
unset SDL_JOYSTICK_DEVICE
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
ready=0; for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL setup: daemon not ready"; exit 1; }

PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
UDEV="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so"

SP_VARY=1 VINPUT_SOCKET="$VINPUT_SOCKET" VINPUT_ROLE=producer LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_switch_producer" p26-vary >"$WORK/prod.log" 2>&1 & PROD=$!
ready=0; for _ in $(seq 1 400); do grep -q '^ready' "$WORK/prod.log" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL setup: producer not ready"; cat "$WORK/prod.log" >&2; exit 1; }

fail=0
for backend in hidapi evdev; do
    extra=""
    [ "$backend" = evdev ] && extra="SDL_JOYSTICK_HIDAPI=0"
    env $extra LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
        "$BUILD/motion_vary_test" >"$WORK/vary-$backend.out" 2>&1
    rc=$?
    cat "$WORK/vary-$backend.out"
    if [ "$rc" -eq 0 ] && grep -q 'motion vary ok' "$WORK/vary-$backend.out"; then
        echo "PASS motion-vary-$backend"
    else
        echo "FAIL motion-vary-$backend rc=$rc"; fail=1
    fi
done

# FF coexistence: rumble request reaches the same producer while IMU streams.
env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$BUILD/motion_ff_play" "Switch Pro" >"$WORK/ff.out" 2>&1
frc=$?; cat "$WORK/ff.out"
if [ "$frc" -eq 0 ] && grep -q '^rumble ' "$WORK/prod.log"; then
    echo "PASS motion-ff-coexist"
else
    echo "FAIL motion-ff-coexist rc=$frc"; fail=1
fi

# Sensor stop + reconnect: kill producer, restart with a new UNIQ, consumer sees it again.
kill "$PROD" 2>/dev/null; wait "$PROD" 2>/dev/null; PROD=""
SP_VARY=1 VINPUT_SOCKET="$VINPUT_SOCKET" VINPUT_ROLE=producer LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_switch_producer" p26-vary2 >"$WORK/prod2.log" 2>&1 & PROD=$!
ready=0; for _ in $(seq 1 400); do grep -q '^ready' "$WORK/prod2.log" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
if [ "$ready" = 1 ]; then
    env SDL_JOYSTICK_HIDAPI=0 LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
        "$BUILD/motion_vary_test" >"$WORK/vary-reconnect.out" 2>&1
    rc=$?; cat "$WORK/vary-reconnect.out"
    if [ "$rc" -eq 0 ] && grep -q 'motion vary ok' "$WORK/vary-reconnect.out"; then
        echo "PASS motion-reconnect"
    else
        echo "FAIL motion-reconnect rc=$rc"; fail=1
    fi
else
    echo "FAIL motion-reconnect (producer2)"; fail=1
fi

[ "$fail" -eq 0 ] && { echo "PASS p26-motion-timing"; exit 0; }
echo "FAIL p26-motion-timing"; exit 1
