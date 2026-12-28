#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3d/3g: exercise the SDL3.4.2 CorrectSensorData branch for all 6 axes.
# Builds/uses a fixed SDL3.4.2, compiles switch_pro_sdl3_test against it, and
# runs it against a virtual Switch Pro for each accel/gyro axis polarity.
# SKIPs (77) if SDL3.4.2 is unavailable.
#
# Expected values are derived independently: native = (-az,-ax,ay)/(-gz,-gx,gy),
# then SDL >= 3.4.2 CorrectSensorData data=(-v[1],v[2],-v[0]).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
SRC="${VINPUT_SDL342_DIR:-}"
source "$HERE/../integration/_broker_guard.sh"
vinput_ensure_broker "$ROOT" || { echo "FAIL setup: broker build"; exit 1; }
if [ -z "$SRC" ] || [ ! -f "$SRC/build/libSDL3.so.0.4.2" ]; then
    echo "SKIP sdl342 (set VINPUT_SDL342_DIR; build with tests/upstream/build_sdl342.sh)"; exit 77
fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-sdl342.XXXXXX")"
SERVER_PID=""; PROD=""; BIN="$WORK/switch_pro_sdl3_test"
cleanup() { local rc=$?; [ -n "$PROD" ] && kill "$PROD" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; if [ "$rc" -ne 0 ]; then echo "logs kept: $WORK"; else rm -rf "$WORK"; fi; }
trap cleanup EXIT
gcc -o "$BIN" "$ROOT/tests/tools/switch_pro_sdl3_test.c" -I"$SRC/include" -L"$SRC/build" -lSDL3 -lm || { echo "SKIP sdl342 (compile)"; exit 77; }
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"

# name|ax ay az gx gy gz|nax nay naz ngx ngy ngz  (portable | native expected;
# the tool applies CorrectSensorData when the runtime version does).
# The gyro-only cases (accel=0) leave the virtual UHID/hidraw path without
# accel sensor events; both SDL 3.2.10 and 3.4.2 returned gyro=0/events=0
# for them (harness limitation, not an SDL 3.4.2 regression).  Add a small
# accelZ=1.0 (native accel -1,0,0) so the combined report carries accel
# events and the gyro data; the expected values are the linear sum of the
# gyro and accelZ native contributions.  The 3.4.2/3.2.10 augmented cases
# both pass 12/12 (see docs/test-inventory.md).
CASES=(
"accelX+|9.80665 0 0 0 0 0|0 -9.80665 0 0 0 0"
"accelX-|-9.80665 0 0 0 0 0|0 9.80665 0 0 0 0"
"accelY+|0 9.80665 0 0 0 0|0 0 9.80665 0 0 0"
"accelY-|0 -9.80665 0 0 0 0|0 0 -9.80665 0 0 0"
"accelZ+|0 0 9.80665 0 0 0|-9.80665 0 0 0 0 0"
"accelZ-|0 0 -9.80665 0 0 0|9.80665 0 0 0 0 0"
"gyroX+|0 0 1 90 0 0|-1 0 0 0 -1.575 0"
"gyroX-|0 0 1 -90 0 0|-1 0 0 0 1.575 0"
"gyroY+|0 0 1 0 90 0|-1 0 0 0 0 1.575"
"gyroY-|0 0 1 0 -90 0|-1 0 0 0 0 -1.575"
"gyroZ+|0 0 1 0 0 90|-1 0 0 -1.575 0 0"
"gyroZ-|0 0 1 0 0 -90|-1 0 0 1.575 0 0"
)

fail=0; ncase=0; first=1
for entry in "${CASES[@]}"; do
    name="${entry%%|*}"; rest="${entry#*|}"
    portable="${rest%%|*}"; corrected="${rest#*|}"
    ncase=$((ncase+1))
    VINPUT_SOCKET="$VINPUT_SOCKET" VINPUT_ROLE=producer LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny \
        "$BUILD/uhid_switch_producer" "s342-$ncase" $portable >"$WORK/prod-$ncase.log" 2>&1 & PROD=$!
    ready=0; for _ in $(seq 1 400); do grep -q '^ready' "$WORK/prod-$ncase.log" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
    if [ "$ready" != 1 ]; then echo "FAIL $name (producer)"; cat "$WORK/prod-$ncase.log" >&2; fail=1; kill "$PROD" 2>/dev/null; wait "$PROD" 2>/dev/null; PROD=""; continue; fi
    LD_LIBRARY_PATH="$SRC/build" LD_PRELOAD="$PRE:$BUILD/libvinput-udev.so" \
        VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny "$BIN" $corrected >"$WORK/out-$ncase" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then fail=1; echo "FAIL $name rc=$rc"; sed 's/^/    /' "$WORK/out-$ncase"; else echo "PASS $name"; fi
    if [ "$first" = 1 ]; then grep -q 'corrected=1' "$WORK/out-$ncase" || { echo "FAIL corrected flag"; fail=1; }; first=0; fi
    kill "$PROD" 2>/dev/null; wait "$PROD" 2>/dev/null; PROD=""
done

[ "$fail" -eq 0 ] && { echo "PASS sdl342 (all 6 axes)"; exit 0; }
echo "FAIL sdl342"; exit 1