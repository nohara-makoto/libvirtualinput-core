#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P2: inotify add/remove on /dev/input.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-inotify.XXXXXX")"
SERVER_PID=""
PRODUCER_PID=""
FAIL=0

cleanup() {
    [ -n "$PRODUCER_PID" ] && kill "$PRODUCER_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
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

LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/inotify_test" create >"$WORK/create.out" 2>"$WORK/create.err" &
WATCH=$!
sleep 0.3
"$BUILD/producer" 40 >"$WORK/producer.log" 2>&1 &
PRODUCER_PID=$!
wait "$WATCH"
if grep -q 'inotify create ok' "$WORK/create.out"; then
    echo "PASS inotify create"
else
    echo "FAIL inotify create"
    cat "$WORK/create.err" >&2
    FAIL=1
fi

kill "$PRODUCER_PID" 2>/dev/null || true
wait "$PRODUCER_PID" 2>/dev/null || true
PRODUCER_PID=""

LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/inotify_test" delete >"$WORK/delete.out" 2>"$WORK/delete.err" &
WATCH=$!
sleep 0.3
"$BUILD/producer" 2 >"$WORK/producer2.log" 2>&1 &
PRODUCER_PID=$!
wait "$WATCH"
if grep -q 'inotify delete ok' "$WORK/delete.out"; then
    echo "PASS inotify delete"
else
    echo "FAIL inotify delete"
    cat "$WORK/delete.err" >&2
    FAIL=1
fi

exit "$FAIL"