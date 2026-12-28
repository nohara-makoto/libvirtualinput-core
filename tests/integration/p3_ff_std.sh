#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# T22 RED: standard uinput FF handshake, separate consumer/producer processes.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-t22.XXXXXX")"
SERVER_PID=""
PRODUCER_PID=""
CONSUMER_PID=""
FAIL=0
LOGDIR="$WORK/logs"
mkdir -p "$LOGDIR"

cleanup() {
    [ -n "$CONSUMER_PID" ] && kill -9 "$CONSUMER_PID" 2>/dev/null || true
    [ -n "$PRODUCER_PID" ] && kill -9 "$PRODUCER_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
}
trap cleanup EXIT

start_daemon() {
    export XDG_RUNTIME_DIR="$WORK/run-$1"
    mkdir -m 700 "$XDG_RUNTIME_DIR"
    export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
    "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$LOGDIR/$1.daemon.log" 2>&1 &
    SERVER_PID=$!
    for _ in $(seq 1 200); do
        [ -S "$VINPUT_SOCKET" ] && return 0
        kill -0 "$SERVER_PID" 2>/dev/null || return 1
        sleep 0.05
    done
    return 1
}

stop_daemon() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
    SERVER_PID=""
}

run_case() { # mode name expect
    local mode="$1" name="$2" expect="$3"
    local ctl="$WORK/$name.ctl"
    : >"$ctl"
    start_daemon "$name" || { echo "FAIL $name daemon"; FAIL=1; return; }

    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
        "$BUILD/uinput_ff_producer" "$ctl" "$mode" >"$LOGDIR/$name.producer.log" 2>"$LOGDIR/$name.producer.err" &
    PRODUCER_PID=$!
    local ready=0
    for _ in $(seq 1 200); do
        grep -q '^READY$' "$LOGDIR/$name.producer.log" 2>/dev/null && { ready=1; break; }
        kill -0 "$PRODUCER_PID" 2>/dev/null || break
        sleep 0.05
    done
    if [ "$ready" -ne 1 ]; then
        echo "FAIL $name ready"; FAIL=1
        [ -f "$LOGDIR/$name.producer.err" ] && cp "$LOGDIR/$name.producer.err" "$LOGDIR/$name.ready.err"
        stop_daemon; return
    fi

    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
        timeout 10 "$BUILD/uinput_ff_consumer" /dev/input/event1000 "$mode" >"$LOGDIR/$name.consumer.log" 2>"$LOGDIR/$name.consumer.err" &
    CONSUMER_PID=$!

    local begin=0
    for _ in $(seq 1 200); do
        grep -q '^BEGIN ' "$LOGDIR/$name.producer.log" 2>/dev/null && { begin=1; break; }
        kill -0 "$CONSUMER_PID" 2>/dev/null || break
        kill -0 "$PRODUCER_PID" 2>/dev/null || break
        sleep 0.05
    done
    if [ "$begin" -eq 1 ] && ! grep -q '^SFF' "$LOGDIR/$name.consumer.log" 2>/dev/null && kill -0 "$CONSUMER_PID" 2>/dev/null; then
        echo "PASS $name EVIOCSFF blocked"
    else
        echo "FAIL $name EVIOCSFF blocked"; FAIL=1
    fi

    echo end >"$ctl"

    local crc=0 prc=0
    for _ in $(seq 1 200); do
        kill -0 "$CONSUMER_PID" 2>/dev/null || break
        sleep 0.05
    done
    if kill -0 "$CONSUMER_PID" 2>/dev/null; then kill -9 "$CONSUMER_PID"; crc=124; else wait "$CONSUMER_PID"; crc=$?; fi
    CONSUMER_PID=""
    for _ in $(seq 1 100); do
        kill -0 "$PRODUCER_PID" 2>/dev/null || break
        sleep 0.05
    done
    if kill -0 "$PRODUCER_PID" 2>/dev/null; then kill -9 "$PRODUCER_PID"; prc=124; else wait "$PRODUCER_PID"; prc=$?; fi
    PRODUCER_PID=""

    if [ "$expect" = "ok" ]; then
        [ "$crc" -eq 0 ] && grep -q '^SFF ' "$LOGDIR/$name.consumer.log" && echo "PASS $name consumer" || { echo "FAIL $name consumer"; FAIL=1; }
        grep -q '^END ' "$LOGDIR/$name.producer.log" && echo "PASS $name END" || { echo "FAIL $name END"; FAIL=1; }
        grep -q '^EVFF ' "$LOGDIR/$name.producer.log" && echo "PASS $name EVFF" || { echo "FAIL $name EVFF"; FAIL=1; }
        grep -q '^BEGIN_ERASE ' "$LOGDIR/$name.producer.log" && grep -q '^END_ERASE ' "$LOGDIR/$name.producer.log" && echo "PASS $name erase" || { echo "FAIL $name erase"; FAIL=1; }
        [ "$prc" -eq 0 ] && echo "PASS $name producer exit" || { echo "FAIL $name producer exit"; FAIL=1; }
    else
        [ "$crc" -eq 0 ] && grep -q 'SFF_ERR EINVAL' "$LOGDIR/$name.consumer.log" && grep -q '^END 1 retval=-22$' "$LOGDIR/$name.producer.log" && echo "PASS $name abnormal" || { echo "FAIL $name abnormal"; FAIL=1; }
    fi
    stop_daemon
}

run_case ok normal ok
run_case err error err

if [ "$FAIL" -ne 0 ]; then
    echo "logs saved to $LOGDIR"
fi
exit "$FAIL"