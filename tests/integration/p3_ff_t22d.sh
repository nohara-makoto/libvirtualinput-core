#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# T22d RED: update old effect and EV_FF play/stop.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-t22d.XXXXXX")"; SERVER_PID=""; PRODUCER_PID=""; CONSUMER_PID=""; FAIL=0
cleanup() { [ -n "$CONSUMER_PID" ] && kill -9 "$CONSUMER_PID" 2>/dev/null || true; [ -n "$PRODUCER_PID" ] && kill -9 "$PRODUCER_PID" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; wait 2>/dev/null || true; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
CTL="$WORK/ctl"; : >"$CTL"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22d_producer" "$CTL" >"$WORK/producer.log" 2>"$WORK/producer.err" & PRODUCER_PID=$!
for _ in $(seq 1 200); do grep -q '^READY$' "$WORK/producer.log" 2>/dev/null && break; kill -0 "$PRODUCER_PID" 2>/dev/null || break; sleep 0.05; done
if ! grep -q '^READY$' "$WORK/producer.log" 2>/dev/null; then echo "FAIL ready"; FAIL=1; else
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer timeout 10 "$BUILD/t22d_consumer" /dev/input/event1000 >"$WORK/consumer.log" 2>"$WORK/consumer.err" & CONSUMER_PID=$!
    for _ in $(seq 1 200); do grep -q '^BEGIN ' "$WORK/producer.log" 2>/dev/null && break; kill -0 "$CONSUMER_PID" 2>/dev/null || break; sleep 0.05; done
    echo end >"$CTL"
    for _ in $(seq 1 100); do grep -q '^BEGIN ' "$WORK/producer.log" 2>/dev/null && [ "$(grep -c '^BEGIN ' "$WORK/producer.log")" -ge 2 ] && break; sleep 0.05; done
    echo end >"$CTL"
    for _ in $(seq 1 200); do kill -0 "$CONSUMER_PID" 2>/dev/null || break; sleep 0.05; done
    kill -0 "$CONSUMER_PID" 2>/dev/null && kill -9 "$CONSUMER_PID" || wait "$CONSUMER_PID"; CONSUMER_PID=""
    grep -q '^SFF ' "$WORK/consumer.log" && grep -q '^PLAY ' "$WORK/consumer.log" && grep -q '^STOP ' "$WORK/consumer.log" && echo "PASS consumer" || { echo "FAIL consumer"; cat "$WORK/consumer.err" >&2; FAIL=1; }
    grep -q 'old_id=0' "$WORK/producer.log" && echo "PASS old effect" || { echo "FAIL old effect"; FAIL=1; }
    grep -q '^EVFF id=0 value=1$' "$WORK/producer.log" && grep -q '^EVFF id=0 value=0$' "$WORK/producer.log" && echo "PASS EVFF ids" || { echo "FAIL EVFF ids"; FAIL=1; }
    grep -q '^DONE$' "$WORK/producer.log" && echo "PASS producer DONE" || { echo "FAIL producer DONE"; FAIL=1; }
    for _ in $(seq 1 100); do kill -0 "$PRODUCER_PID" 2>/dev/null || break; sleep 0.05; done
    kill -0 "$PRODUCER_PID" 2>/dev/null && kill -9 "$PRODUCER_PID" || wait "$PRODUCER_PID"; PRODUCER_PID=""
fi
[ "$FAIL" -ne 0 ] && echo "logs: $WORK" || rm -rf "$WORK"
exit "$FAIL"