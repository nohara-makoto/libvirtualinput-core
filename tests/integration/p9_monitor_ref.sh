#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P9 Stage2: udev_monitor ref/unref must follow libudev semantics and not leak
# FDs, for the real monitor (OFF / unset / unknown VINPUT_MODE) and the virtual
# monitor.  Runs the 1000-cycle ref/unref lifecycle in each mode.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-monitor-ref.XXXXXX")"
SERVER_PID=""
cleanup() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

fail=0
run_mode() {
    local mode="$1" want_broker="$2"
    local out="$WORK/out.$3"
    if [ "$want_broker" = yes ]; then
        export XDG_RUNTIME_DIR="$WORK/run.$3"; mkdir -m 700 "$XDG_RUNTIME_DIR"
        export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
        "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.$3.log" 2>&1 & SERVER_PID=$!
        for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
    else
        unset VINPUT_SOCKET XDG_RUNTIME_DIR
    fi
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" \
        VINPUT_MODE="$mode" VINPUT_ROLE=consumer \
        "$BUILD/monitor_ref_test" >"$out" 2>"$WORK/err.$3"
    local rc=$?
    cat "$out"; cat "$WORK/err.$3" >&2
    if [ "$rc" -eq 0 ] && grep -q 'monitor ref ok' "$out"; then
        echo "PASS monitor-ref($3)"
    else
        echo "FAIL monitor-ref($3)"
        fail=1
    fi
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    SERVER_PID=""
}

# Real monitor: OFF, unset, and an unknown value must all behave like libudev.
run_mode off    no  off
run_mode ""     no  unset
run_mode bogus  no  unknown
# Virtual monitor: existing behaviour must keep working (broker present).
run_mode virtual yes virtual

exit "$fail"