#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P1: T12 slow reader, T13 session isolation, T35 re-exec scope removal.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-misc.XXXXXX")"
SERVER_PID=""
A_PID=""
PRODUCER_PID=""
FAIL=0

cleanup() {
    [ -n "$PRODUCER_PID" ] && kill "$PRODUCER_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    [ -n "$A_PID" ] && kill "$A_PID" 2>/dev/null || true
    pkill -f "vinputd --socket $WORK" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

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

# T12: slow reader must be told about overflow; fast reader is unaffected.
start_daemon "$WORK/run" || { echo "FAIL daemon"; exit 1; }
"$BUILD/producer" 400 >"$WORK/producer.log" 2>&1 &
PRODUCER_PID=$!
for _ in $(seq 1 100); do
    grep -q '^ready ' "$WORK/producer.log" 2>/dev/null && break
    sleep 0.05
done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/evread" /dev/input/event1000 8 >"$WORK/fast.out" 2>/dev/null
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/slowread" /dev/input/event1000 8000 >"$WORK/slow.out" 2>/dev/null
if grep -q 'dropped=1' "$WORK/slow.out"; then echo "PASS overflow marker"; else echo "FAIL overflow marker"; cat "$WORK/slow.out"; FAIL=1; fi
if [ "$(grep -c '^event ' "$WORK/fast.out")" -ge 8 ]; then echo "PASS fast reader unaffected"; else echo "FAIL fast reader unaffected"; FAIL=1; fi

kill "$PRODUCER_PID" 2>/dev/null || true
PRODUCER_PID=""
kill "$SERVER_PID" 2>/dev/null || true
wait "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""

# T13: a second daemon must not see the first daemon's devices.
start_daemon "$WORK/runA" || { echo "FAIL daemon A"; exit 1; }
A_PID="$SERVER_PID"
"$BUILD/producer" 40 >"$WORK/pa.log" 2>&1 &
PRODUCER_PID=$!
for _ in $(seq 1 100); do
    grep -q '^ready ' "$WORK/pa.log" 2>/dev/null && break
    sleep 0.05
done
export VINPUT_SOCKET="$WORK/runA/control.sock"
A_SOCK="$VINPUT_SOCKET"
export XDG_RUNTIME_DIR="$WORK/runB"
mkdir -m 700 "$XDG_RUNTIME_DIR"
B_SOCK="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$B_SOCK" >"$WORK/daemonB.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 100); do
    [ -S "$B_SOCK" ] && break
    sleep 0.05
done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_SOCKET="$B_SOCK" "$BUILD/evread" /dev/input/event1000 1 >"$WORK/iso.out" 2>/dev/null
if [ $? -ne 0 ]; then echo "PASS session isolation"; else echo "FAIL session isolation"; FAIL=1; fi

# T35: a re-exec with VINPUT_MODE=off must not be virtualised.
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_SOCKET="$A_SOCK" sh -c "VINPUT_MODE=off '$BUILD/evread' /dev/input/event1000 1" \
    >"$WORK/reexec.out" 2>/dev/null
if [ $? -ne 0 ]; then echo "PASS re-exec disables virtualisation"; else echo "FAIL re-exec disables virtualisation"; FAIL=1; fi
echo plain >"$WORK/plain.txt"
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_SOCKET="$A_SOCK" sh -c "VINPUT_MODE=off cat '$WORK/plain.txt'" >"$WORK/plain.out" 2>/dev/null
if [ "$(cat "$WORK/plain.out")" = "plain" ]; then echo "PASS re-exec ordinary I/O"; else echo "FAIL re-exec ordinary I/O"; FAIL=1; fi

kill "$PRODUCER_PID" 2>/dev/null || true
PRODUCER_PID=""
kill "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""
kill "$A_PID" 2>/dev/null || true
A_PID=""

exit "$FAIL"