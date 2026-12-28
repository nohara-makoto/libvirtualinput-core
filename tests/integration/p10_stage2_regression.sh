#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 2 additional regression:
#   - two controllers (variants A/B) are enumerated separately with live sensors
#   - FF roundtrip (ff_test) still works with motion devices present
# The value-routed + kill-isolation + same-producer FF roundtrip checks live in
# p10_stage2_values.sh; ff_test is kept as the separate-device coexistence test.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-s2reg.XXXXXX")"
SERVER_PID=""; PA=""; PB=""
cleanup() { local rc=$?; [ -n "$PB" ] && kill "$PB" 2>/dev/null || true; [ -n "$PA" ] && kill "$PA" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; if [ "$rc" -ne 0 ]; then echo "logs kept: $WORK"; else rm -rf "$WORK"; fi; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
unset SDL_JOYSTICK_DEVICE
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
ready=0; for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL setup: daemon not ready"; exit 1; }

PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
UDEV="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so"
fail=0

VINPUT_SOCKET="$VINPUT_SOCKET" VINPUT_ROLE=producer "$BUILD/motion_producer" ctrl-A A >"$WORK/pa.log" 2>&1 & PA=$!
VINPUT_SOCKET="$VINPUT_SOCKET" VINPUT_ROLE=producer "$BUILD/motion_producer" ctrl-B B >"$WORK/pb.log" 2>&1 & PB=$!
ready=0; for _ in $(seq 1 400); do grep -q '^ready ' "$WORK/pa.log" 2>/dev/null && grep -q '^ready ' "$WORK/pb.log" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
[ "$ready" = 1 ] || { echo "FAIL setup: producers not ready"; cat "$WORK/pa.log" "$WORK/pb.log" >&2; exit 1; }

# 1) Two controllers, distinct values, per-controller sensor events.
env LD_PRELOAD="$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$BUILD/motion_multi_test" >"$WORK/multi.out" 2>&1
rc=$?; cat "$WORK/multi.out"
if [ "$rc" -eq 0 ] && grep -q 'multi ok' "$WORK/multi.out"; then echo "PASS s2-multi"; else echo "FAIL s2-multi"; fail=1; fi

# 2) FF roundtrip coexists with the running motion producers (ff_test).
env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=both VINPUT_REAL_INPUT=deny \
    "$BUILD/ff_test" >"$WORK/ff.out" 2>&1
rc=$?; cat "$WORK/ff.out"
if [ "$rc" -eq 0 ] && grep -q 'ff ok' "$WORK/ff.out"; then echo "PASS s2-ff"; else echo "FAIL s2-ff"; fail=1; fi

if [ "$fail" -eq 0 ]; then echo "PASS stage2-regression"; exit 0; fi
echo "FAIL stage2-regression"; exit 1