#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P1: T29/T36 ordinary-I/O benchmark across preload states.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-bench.XXXXXX")"
SERVER_PID=""
PRODUCER_PID=""

cleanup() {
    [ -n "$PRODUCER_PID" ] && kill "$PRODUCER_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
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

echo "== A: no preload =="
"$BUILD/bench" 20000
echo "== B: preload, mode off =="
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=off "$BUILD/bench" 20000
echo "== C: virtual, no virtual fd =="
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_SOCKET="$VINPUT_SOCKET" "$BUILD/bench" 20000
echo "== D: virtual, virtual fd open =="
VINPUT_BENCH_VFD=1 LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_SOCKET="$VINPUT_SOCKET" "$BUILD/bench" 20000

kill "$PRODUCER_PID" 2>/dev/null || true
PRODUCER_PID=""
kill "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""
exit 0