#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# T22a RED: normal upload handshake only.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-t22a.XXXXXX")"
SERVER_PID=""
PRODUCER_PID=""
CONSUMER_PID=""
FAIL=0

cleanup() {
    [ -n "$CONSUMER_PID" ] && kill -9 "$CONSUMER_PID" 2>/dev/null || true
    [ -n "$PRODUCER_PID" ] && kill -9 "$PRODUCER_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
}
trap cleanup EXIT

export XDG_RUNTIME_DIR="$WORK/run"
mkdir -m 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
CTL="$WORK/ctl"
: >"$CTL"

"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 200); do
    [ -S "$VINPUT_SOCKET" ] && break
    kill -0 "$SERVER_PID" 2>/dev/null || break
    sleep 0.05
done

LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    "$BUILD/t22a_producer" "$CTL" >"$WORK/producer.log" 2>"$WORK/producer.err" &
PRODUCER_PID=$!
for _ in $(seq 1 200); do
    grep -q '^READY$' "$WORK/producer.log" 2>/dev/null && break
    kill -0 "$PRODUCER_PID" 2>/dev/null || break
    sleep 0.05
done
if ! grep -q '^READY$' "$WORK/producer.log" 2>/dev/null; then
    echo "FAIL producer ready"; FAIL=1
else
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
        timeout 10 "$BUILD/t22a_consumer" /dev/input/event1000 >"$WORK/consumer.log" 2>"$WORK/consumer.err" &
    CONSUMER_PID=$!

    for _ in $(seq 1 200); do
        grep -q '^BEGIN ' "$WORK/producer.log" 2>/dev/null && break
        kill -0 "$CONSUMER_PID" 2>/dev/null || break
        sleep 0.05
    done
    if grep -q '^BEGIN ' "$WORK/producer.log" 2>/dev/null && kill -0 "$CONSUMER_PID" 2>/dev/null && ! grep -q '^SFF ' "$WORK/consumer.log" 2>/dev/null; then
        echo "PASS EVIOCSFF blocked"
    else
        echo "FAIL EVIOCSFF blocked"; FAIL=1
    fi

    echo end >"$CTL"
    for _ in $(seq 1 200); do
        kill -0 "$CONSUMER_PID" 2>/dev/null || break
        sleep 0.05
    done
    if kill -0 "$CONSUMER_PID" 2>/dev/null; then kill -9 "$CONSUMER_PID"; else wait "$CONSUMER_PID"; fi
    CONSUMER_PID=""

    prod_id=$(sed -n 's/^BEGIN [0-9]* id=\([0-9]*\)$/\1/p' "$WORK/producer.log" | head -1)
    cons_id=$(sed -n 's/^SFF \([0-9]*\)$/\1/p' "$WORK/consumer.log" | head -1)
    if grep -q '^SFF ' "$WORK/consumer.log" && [ -n "$prod_id" ] && [ "$prod_id" = "$cons_id" ]; then
        echo "PASS consumer $(cat "$WORK/consumer.log") id=$cons_id"
    else
        echo "FAIL consumer"; cat "$WORK/consumer.err" >&2; FAIL=1
    fi
    if grep -q '^END ' "$WORK/producer.log"; then
        echo "PASS producer END"
    else
        echo "FAIL producer END"; FAIL=1
    fi
fi

if [ "$FAIL" -ne 0 ]; then
    echo "logs: $WORK"
else
    rm -rf "$WORK"
fi
exit "$FAIL"