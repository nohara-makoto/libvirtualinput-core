#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P1 regression: multi-reader, path selection, mode off, crash isolation,
# daemon failure isolation and static artifact checks.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-reg.XXXXXX")"
SERVER_PID=""
PRODUCER_PID=""
FAIL=0

cleanup() {
    [ -n "$PRODUCER_PID" ] && kill -9 "$PRODUCER_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAIL=1; }

start_daemon() {
    export XDG_RUNTIME_DIR="$WORK/run"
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

start_producer() {
    "$BUILD/producer" 60 >"$WORK/producer.log" 2>&1 &
    PRODUCER_PID=$!
    for _ in $(seq 1 100); do
        grep -q '^ready ' "$WORK/producer.log" 2>/dev/null && return 0
        sleep 0.05
    done
    return 1
}

consumer() { # role outfile count node
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
        VINPUT_SOCKET="$VINPUT_SOCKET" "$BUILD/evread" "$4" "$3" >"$2" 2>"$2.err"
}

start_daemon || { fail "daemon start"; exit 1; }
start_producer || { fail "producer start"; exit 1; }

# T05: two readers on the same device.
consumer x "$WORK/r1.out" 8 /dev/input/event1000 &
R1=$!
consumer x "$WORK/r2.out" 8 /dev/input/event1000 &
R2=$!
wait "$R1" "$R2"
if [ "$(grep -c '^event ' "$WORK/r1.out")" -ge 8 ] && [ "$(grep -c '^event ' "$WORK/r2.out")" -ge 8 ]; then
    pass "two readers"
else
    fail "two readers"
fi

# T28: path selection must not accept near-miss names.
consumer x "$WORK/bad1.out" 1 /dev/input/event1000.bak
[ $? -ne 0 ] && pass "path suffix rejected" || fail "path suffix rejected"
consumer x "$WORK/bad2.out" 1 /dev/input/event999
[ $? -ne 0 ] && pass "path range rejected" || fail "path range rejected"

wait "$PRODUCER_PID" 2>/dev/null || true
PRODUCER_PID=""

# T08: producer crash removes the device.
start_producer || { fail "producer restart"; exit 1; }
kill -9 "$PRODUCER_PID" 2>/dev/null
wait "$PRODUCER_PID" 2>/dev/null || true
PRODUCER_PID=""
sleep 0.2
consumer x "$WORK/crash.out" 1 /dev/input/event1000
[ $? -ne 0 ] && pass "producer crash cleanup" || fail "producer crash cleanup"

# T27: daemon failure only affects virtual operations.
start_producer || { fail "producer restart 2"; exit 1; }
consumer x "$WORK/blocked.out" 1000 /dev/input/event1000 &
BLOCKED=$!
sleep 0.3
kill "$SERVER_PID" 2>/dev/null
wait "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""
wait "$BLOCKED"
[ $? -ne 0 ] && pass "daemon kill wakes reader" || fail "daemon kill wakes reader"
echo plain >"$WORK/plain.txt"
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_SOCKET="$VINPUT_SOCKET" sh -c "cat '$WORK/plain.txt'" >"$WORK/plain.out" 2>/dev/null
[ "$(cat "$WORK/plain.out")" = "plain" ] && pass "ordinary I/O after daemon death" || fail "ordinary I/O after daemon death"

kill "$PRODUCER_PID" 2>/dev/null || true
PRODUCER_PID=""

# T26: VINPUT_MODE=off is full delegation.
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=off VINPUT_SOCKET="$VINPUT_SOCKET" \
    "$BUILD/evread" /dev/input/event1000 1 >"$WORK/off.out" 2>/dev/null
[ $? -ne 0 ] && pass "mode off delegates" || fail "mode off delegates"
echo off >"$WORK/off.txt"
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=off \
    sh -c "cat '$WORK/off.txt'" >"$WORK/offcat.out" 2>/dev/null
[ "$(cat "$WORK/offcat.out")" = "off" ] && pass "mode off ordinary I/O" || fail "mode off ordinary I/O"

# T34: static artifacts.
if readelf -l "$ROOT/target/x86_64-unknown-linux-musl/release/vinputd" 2>/dev/null | grep -q INTERP; then
    fail "vinputd static"
else
    pass "vinputd static"
fi
if readelf -d "$ROOT/target/x86_64-unknown-linux-musl/release/vinputd" 2>/dev/null | grep -q NEEDED; then
    fail "vinputd no DT_NEEDED"
else
    pass "vinputd no DT_NEEDED"
fi
if readelf -l "$ROOT/target/x86_64-unknown-linux-musl/release/vinputctl" 2>/dev/null | grep -q INTERP; then
    fail "vinputctl static"
else
    pass "vinputctl static"
fi

exit "$FAIL"