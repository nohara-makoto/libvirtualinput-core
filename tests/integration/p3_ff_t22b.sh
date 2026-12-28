#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# T22b RED: abnormal upload retval=-EINVAL.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-t22b.XXXXXX")"
SERVER_PID=""; PRODUCER_PID=""; CONSUMER_PID=""; FAIL=0
cleanup() { [ -n "$CONSUMER_PID" ] && kill -9 "$CONSUMER_PID" 2>/dev/null || true; [ -n "$PRODUCER_PID" ] && kill -9 "$PRODUCER_PID" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; wait 2>/dev/null || true; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
CTL="$WORK/ctl"; : >"$CTL"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; kill -0 "$SERVER_PID" 2>/dev/null || break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22b_producer" "$CTL" >"$WORK/producer.log" 2>"$WORK/producer.err" & PRODUCER_PID=$!
for _ in $(seq 1 200); do grep -q '^READY$' "$WORK/producer.log" 2>/dev/null && break; kill -0 "$PRODUCER_PID" 2>/dev/null || break; sleep 0.05; done
if ! grep -q '^READY$' "$WORK/producer.log" 2>/dev/null; then echo "FAIL producer ready"; FAIL=1; else
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer timeout 10 "$BUILD/t22b_consumer" /dev/input/event1000 >"$WORK/consumer.log" 2>"$WORK/consumer.err" & CONSUMER_PID=$!
    for _ in $(seq 1 200); do grep -q '^BEGIN ' "$WORK/producer.log" 2>/dev/null && break; kill -0 "$CONSUMER_PID" 2>/dev/null || break; sleep 0.05; done
    if grep -q '^BEGIN ' "$WORK/producer.log" 2>/dev/null && kill -0 "$CONSUMER_PID" 2>/dev/null && ! grep -q '^SFF' "$WORK/consumer.log" 2>/dev/null; then echo "PASS EVIOCSFF blocked"; else echo "FAIL EVIOCSFF blocked"; FAIL=1; fi
    for _ in $(seq 1 17); do
        for _ in $(seq 1 200); do grep -q '^BEGIN ' "$WORK/producer.log" 2>/dev/null && break; sleep 0.05; done
        echo err >"$CTL"
        sleep 0.1
    done
    echo end >"$CTL"
    for _ in $(seq 1 200); do kill -0 "$CONSUMER_PID" 2>/dev/null || break; sleep 0.05; done
    if kill -0 "$CONSUMER_PID" 2>/dev/null; then kill -9 "$CONSUMER_PID"; else wait "$CONSUMER_PID"; fi
    CONSUMER_PID=""
    if grep -q 'SFF_ERR EINVAL x17' "$WORK/consumer.log" && grep -q '^SFF ' "$WORK/consumer.log"; then echo "PASS abnormal then success"; else echo "FAIL abnormal then success"; cat "$WORK/consumer.err" >&2; FAIL=1; fi
    grep -q '^DONE$' "$WORK/producer.log" && echo "PASS producer DONE" || { echo "FAIL producer DONE"; FAIL=1; }
    if grep -q '^END 1 retval=-22$' "$WORK/producer.log"; then echo "PASS producer retval"; else echo "FAIL producer retval"; FAIL=1; fi
    for _ in $(seq 1 100); do kill -0 "$PRODUCER_PID" 2>/dev/null || break; sleep 0.05; done
    if kill -0 "$PRODUCER_PID" 2>/dev/null; then kill -9 "$PRODUCER_PID"; else wait "$PRODUCER_PID"; fi
    PRODUCER_PID=""
fi
[ "$FAIL" -ne 0 ] && echo "logs: $WORK" || rm -rf "$WORK"
exit "$FAIL"