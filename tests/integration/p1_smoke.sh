#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P1 smoke: C ABI producer -> preload consumer over the daemon.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-p1.XXXXXX")"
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

"$BUILD/producer" 20 >"$WORK/producer.log" 2>&1 &
PRODUCER_PID=$!
for _ in $(seq 1 100); do
    grep -q '^ready ' "$WORK/producer.log" 2>/dev/null && break
    sleep 0.05
done

export LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
export VINPUT_MODE=virtual
export VINPUT_ROLE=consumer

"$BUILD/evread" /dev/input/event1000 8 >"$WORK/evread.out" 2>"$WORK/evread.err"
"$BUILD/jsread" /dev/input/js1000 24 >"$WORK/jsread.out" 2>"$WORK/jsread.err"

wait "$PRODUCER_PID" || true
PRODUCER_PID=""

fail=0
check() { # name condition
    if [ "$2" = "1" ]; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi
}

if grep -q '^ready ' "$WORK/producer.log"; then check "producer ready" 1; else check "producer ready" 0; fi
if grep -q 'name=Virtual Xbox 360 compatible gamepad' "$WORK/evread.out"; then check "evdev identity" 1; else check "evdev identity" 0; fi
if [ "$(grep -c '^event ' "$WORK/evread.out")" -ge 8 ]; then check "evdev events" 1; else check "evdev events" 0; fi
if grep -q 'name=Virtual Xbox 360 compatible gamepad' "$WORK/jsread.out"; then check "joydev identity" 1; else check "joydev identity" 0; fi
if [ "$(grep -c '^event ' "$WORK/jsread.out")" -ge 8 ]; then check "joydev events" 1; else check "joydev events" 0; fi
if grep -q '^done$' "$WORK/producer.log"; then check "producer done" 1; else check "producer done" 0; fi

echo "--- evread ---"
cat "$WORK/evread.out"
echo "--- jsread ---"
cat "$WORK/jsread.out"
exit "$fail"