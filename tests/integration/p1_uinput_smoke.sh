#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P1 smoke: legacy uinput producer (under preload) -> preload evdev consumer.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-uinput.XXXXXX")"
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

LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    "$BUILD/uinput_producer" >"$WORK/producer.log" 2>&1 &
PRODUCER_PID=$!
for _ in $(seq 1 100); do
    grep -q '^ready' "$WORK/producer.log" 2>/dev/null && break
    sleep 0.05
done

LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/evread" /dev/input/event1000 8 >"$WORK/evread.out" 2>"$WORK/evread.err"

wait "$PRODUCER_PID" || true
PRODUCER_PID=""

fail=0
if grep -q '^ready' "$WORK/producer.log"; then echo "PASS uinput ready"; else echo "FAIL uinput ready"; fail=1; fi
if grep -q 'name=Virtual uinput test pad' "$WORK/evread.out"; then echo "PASS evdev identity"; else echo "FAIL evdev identity"; fail=1; fi
if [ "$(grep -c '^event ' "$WORK/evread.out")" -ge 8 ]; then echo "PASS evdev events"; else echo "FAIL evdev events"; fail=1; fi
if grep -q '^done$' "$WORK/producer.log"; then echo "PASS uinput done"; else echo "FAIL uinput done"; fail=1; fi

echo "--- evread ---"
cat "$WORK/evread.out"
exit "$fail"