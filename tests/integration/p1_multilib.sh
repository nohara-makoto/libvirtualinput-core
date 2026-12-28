#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P1: T14 multiarch — amd64 daemon serves amd64 and i386 consumers.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
BUILD32="$ROOT/build32"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-multi.XXXXXX")"
SERVER_PID=""
PRODUCER_PID=""
FAIL=0

cleanup() {
    [ -n "$PRODUCER_PID" ] && kill "$PRODUCER_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

if [ ! -x "$BUILD32/evread" ]; then
    echo "SKIP multiarch (build32 missing)"
    exit 0
fi

start_daemon() { # dir
    export XDG_RUNTIME_DIR="$1"
    mkdir -m 700 "$XDG_RUNTIME_DIR"
    export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
    "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
    SERVER_PID=$!
    for _ in $(seq 1 100); do
        [ -S "$VINPUT_SOCKET" ] && return 0
        sleep 0.05
    done
    return 1
}

stop_daemon() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
    SERVER_PID=""
}

# i386 fd ops on a private daemon so its uinput device is device 1.
start_daemon "$WORK/run1" || { echo "FAIL daemon"; exit 1; }
LD_PRELOAD="$BUILD32/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=both \
    "$BUILD32/fd_ops" >"$WORK/fd32.out" 2>"$WORK/fd32.err"
rc=$?
if [ "$rc" -eq 0 ]; then echo "PASS i386 fd ops"; else echo "FAIL i386 fd ops"; cat "$WORK/fd32.err"; FAIL=1; fi
stop_daemon

# i386 lifecycle on the private daemon (device 1).
start_daemon "$WORK/run1" || { echo "FAIL daemon"; exit 1; }
LD_PRELOAD="$BUILD32/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=both \
    "$BUILD32/lifecycle" >"$WORK/life32.out" 2>"$WORK/life32.err"
rc=$?
if [ "$rc" -eq 0 ]; then echo "PASS i386 lifecycle"; else echo "FAIL i386 lifecycle"; cat "$WORK/life32.err"; FAIL=1; fi
stop_daemon

# amd64 + i386 readers on a fresh daemon.
start_daemon "$WORK/run2" || { echo "FAIL daemon"; exit 1; }
"$BUILD/producer" 200 >"$WORK/producer.log" 2>&1 &
PRODUCER_PID=$!
for _ in $(seq 1 100); do
    grep -q '^ready ' "$WORK/producer.log" 2>/dev/null && break
    sleep 0.05
done

LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/evread" /dev/input/event1000 8 >"$WORK/amd64.out" 2>"$WORK/amd64.err" &
A=$!
LD_PRELOAD="$BUILD32/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD32/evread" /dev/input/event1000 8 >"$WORK/i386.out" 2>"$WORK/i386.err" &
B=$!
wait "$A" "$B"

if [ "$(grep -c '^event ' "$WORK/amd64.out")" -ge 8 ]; then echo "PASS amd64 reader"; else echo "FAIL amd64 reader"; FAIL=1; fi
if [ "$(grep -c '^event ' "$WORK/i386.out")" -ge 8 ]; then echo "PASS i386 reader"; else echo "FAIL i386 reader"; FAIL=1; fi

kill "$PRODUCER_PID" 2>/dev/null || true
PRODUCER_PID=""
stop_daemon

exit "$FAIL"