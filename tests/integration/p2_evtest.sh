#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P2: evtest capability listing on the virtual pad.
set -uo pipefail
command -v evtest >/dev/null 2>&1 || { echo "SKIP p2_evtest: evtest not installed"; exit 77; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-evtest.XXXXXX")"
SERVER_PID=""; P=""; FAIL=0
cleanup() { [ -n "$P" ] && kill "$P" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; wait 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22h_producer" >"$WORK/p.log" 2>&1 & P=$!
for _ in $(seq 1 200); do grep -q '^READY$' "$WORK/p.log" 2>/dev/null && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    timeout 3 evtest /dev/input/event1000 >"$WORK/ev.log" 2>&1 || true
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$BUILD/evbit_test" /dev/input/event1000 ff >"$WORK/evbit.out" 2>&1
grep -qx 'evbit ok' "$WORK/evbit.out" && echo "PASS evbit bounds" || { echo "FAIL evbit bounds"; cat "$WORK/evbit.out" >&2; FAIL=1; }
grep -q 'Event type 0 (EV_SYN)' "$WORK/ev.log" && echo "PASS EV_SYN" || { echo "FAIL EV_SYN"; FAIL=1; }
grep -q 'Event type 1 (EV_KEY)' "$WORK/ev.log" && echo "PASS EV_KEY" || { echo "FAIL EV_KEY"; FAIL=1; }
grep -q 'Event type 3 (EV_ABS)' "$WORK/ev.log" && echo "PASS EV_ABS" || { echo "FAIL EV_ABS"; FAIL=1; }
grep -q 'Event type 21 (EV_FF)' "$WORK/ev.log" && grep -q 'FF_RUMBLE' "$WORK/ev.log" && echo "PASS EV_FF" || { echo "FAIL EV_FF"; FAIL=1; }
! grep -q 'Event type 2 (EV_REL)' "$WORK/ev.log" && ! grep -q 'Event type 4 (EV_MSC)' "$WORK/ev.log" && echo "PASS no extra caps" || { echo "FAIL no extra caps"; FAIL=1; }
[ "$FAIL" -eq 0 ] && echo "PASS evtest caps" || echo "FAIL evtest caps"
exit "$FAIL"