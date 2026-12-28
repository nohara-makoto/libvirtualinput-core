#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3c: broker must not stall when a producer never reads async
# UHID events (START/STOP).  A non-reading flooder runs concurrently with a
# liveness probe; both must complete within their time bounds.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-uhid-stall.XXXXXX")"
SERVER_PID=""; STALL_PID=""
cleanup() { [ -n "$STALL_PID" ] && kill "$STALL_PID" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done

PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"

# Non-reading flooder (bounded so a synchronous broker fails fast).
timeout 8 env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_stall_test" 4000 >"$WORK/stall.out" 2>"$WORK/stall.err" &
STALL_PID=$!
sleep 0.3
timeout 5 env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_ping" >"$WORK/ping.out" 2>"$WORK/ping.err"
pingrc=$?
wait "$STALL_PID"; stallrc=$?
STALL_PID=""

cat "$WORK/stall.out"; cat "$WORK/stall.err" >&2
cat "$WORK/ping.out"; cat "$WORK/ping.err" >&2
if [ "$pingrc" -eq 0 ] && grep -q 'ping ok' "$WORK/ping.out" \
   && [ "$stallrc" -eq 0 ] && grep -q 'stall done' "$WORK/stall.out"; then
    echo "PASS uhid-stall"; exit 0
fi
echo "FAIL uhid-stall (pingrc=$pingrc stallrc=$stallrc)"; exit 1