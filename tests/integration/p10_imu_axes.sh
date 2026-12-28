#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3d/3g: all-6-axis IMU integration test (raw HID -> evdev -> SDL).
#
# For each of accel/gyro X/Y/Z in both polarities, a synthetic producer sends a
# portable IMU vector.  The broker applies the libvirtualhid packer order
# (-Z,-X,Y) and hid-nintendo native evdev order (accel X@0,Y@2,Z@4,
# gyro X@6,Y@8,Z@10).  The SDL consumer verifies the physical vector.
#
# Expected values are derived independently from the kernel/UAPI and the
# documented SDL behaviour, NOT from the implementation:
#   native accel = (-az, -ax, ay) ; native gyro = (-gz, -gx, gy)
#   SDL2 2.32.4 / SDL3 3.2.10 expose native evdev (no CorrectSensorData).
#   SDL3 >= 3.4.2 applies CorrectSensorData data=(-v[1],v[2],-v[0]).
#
# The SDL3.4.2 all-axes pass is handled by tests/upstream/p10_sdl342.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
source "$HERE/_broker_guard.sh"
vinput_ensure_broker "$ROOT" || { echo "FAIL setup: broker build"; exit 1; }
SDL2BIN="$BUILD/switch_pro_sdl_test"; SDL3BIN="$BUILD/switch_pro_sdl3_test"
[ -x "$SDL2BIN" ] && [ -x "$SDL3BIN" ] || { echo "FAIL setup: SDL test binaries missing (sdl2=$SDL2BIN sdl3=$SDL3BIN)"; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-imuaxes.XXXXXX")"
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

# name|ax ay az gx gy gz|nax nay naz ngx ngy ngz  (portable | native expected)
CASES=(
"accelX+|9.80665 0 0 0 0 0|0 -9.80665 0 0 0 0"
"accelX-|-9.80665 0 0 0 0 0|0 9.80665 0 0 0 0"
"accelY+|0 9.80665 0 0 0 0|0 0 9.80665 0 0 0"
"accelY-|0 -9.80665 0 0 0 0|0 0 -9.80665 0 0 0"
"accelZ+|0 0 9.80665 0 0 0|-9.80665 0 0 0 0 0"
"accelZ-|0 0 -9.80665 0 0 0|9.80665 0 0 0 0 0"
"gyroX+|0 0 0 90 0 0|0 0 0 0 -1.575 0"
"gyroX-|0 0 0 -90 0 0|0 0 0 0 1.575 0"
"gyroY+|0 0 0 0 90 0|0 0 0 0 0 1.575"
"gyroY-|0 0 0 0 -90 0|0 0 0 0 0 -1.575"
"gyroZ+|0 0 0 0 0 90|0 0 0 -1.575 0 0"
"gyroZ-|0 0 0 0 0 -90|0 0 0 1.575 0 0"
)

fail=0; ncase=0; ran=0
for entry in "${CASES[@]}"; do
    name="${entry%%|*}"; rest="${entry#*|}"
    portable="${rest%%|*}"; native="${rest#*|}"
    ncase=$((ncase+1))
    uniq="imua-$ncase"
    VINPUT_SOCKET="$VINPUT_SOCKET" VINPUT_ROLE=producer LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny \
        "$BUILD/uhid_switch_producer" "$uniq" $portable >"$WORK/prod-$ncase.log" 2>&1 & PROD=$!
    ready=0; for _ in $(seq 1 400); do grep -q '^ready' "$WORK/prod-$ncase.log" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
    if [ "$ready" != 1 ]; then echo "FAIL $name (producer)"; cat "$WORK/prod-$ncase.log" >&2; fail=1; kill "$PROD" 2>/dev/null; wait "$PROD" 2>/dev/null; PROD=""; continue; fi

    ok=1
    for sdl in sdl2 sdl3; do
        if [ "$sdl" = sdl2 ]; then BIN="$SDL2BIN"; else BIN="$SDL3BIN"; fi
        # Pin the evdev backend: this test verifies the kernel-native IMU
        # axis order produced by the broker's evdev conversion. With
        # hidraw virtualization (P16b) SDL would otherwise claim the
        # device via HIDAPI, whose Switch IMU stream does not flow with
        # this producer on the real kernel either (verified in P16b).
        env LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
            SDL_JOYSTICK_HIDAPI=0 \
            "$BIN" $native >"$WORK/$sdl-$ncase.out" 2>&1
        rc=$?
        ran=$((ran+1))
        if [ "$rc" -ne 0 ]; then ok=0; echo "FAIL $name ($sdl) rc=$rc"; sed 's/^/    /' "$WORK/$sdl-$ncase.out"; fi
    done
    [ "$ok" = 1 ] && echo "PASS $name" || fail=1
    kill "$PROD" 2>/dev/null; wait "$PROD" 2>/dev/null; PROD=""
done

# A required test that did not execute is a failure, never a silent PASS.
expected=$((ncase * 2))
if [ "$ran" -ne "$expected" ]; then echo "FAIL imu-axes: executed $ran/$expected SDL runs"; fail=1; fi
[ "$fail" -eq 0 ] && { echo "PASS imu-axes ($ran runs, $ncase cases x SDL2/SDL3)"; exit 0; }
echo "FAIL imu-axes"; exit 1