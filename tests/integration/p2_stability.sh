#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Stability: fixed 125 Hz x 10 s = 1250 frames.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-stab.XXXXXX")"
SERVER_PID=""; P=""; C=""; FAIL=0
cleanup() { [ -n "$C" ] && kill -9 "$C" 2>/dev/null || true; [ -n "$P" ] && kill "$P" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/d.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    "$BUILD/stability_producer" 125 1250 "$WORK/go" >"$WORK/p.log" 2>&1 & P=$!
for _ in $(seq 1 100); do grep -q '^READY$' "$WORK/p.log" 2>/dev/null && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    timeout 20 "$BUILD/stability_consumer" /dev/input/event1000 1250 "$WORK/go" >"$WORK/c.out" 2>"$WORK/c.err"
crc=$?
wait "$P" || true; P=""
cat "$WORK/c.out"; cat "$WORK/c.err" >&2
if [ "$crc" -eq 0 ] && grep -q 'missing=0 dup=0' "$WORK/c.out"; then
    echo "PASS stability 125Hz"
else
    echo "FAIL stability 125Hz"; FAIL=1
fi
[ "$FAIL" -ne 0 ] && echo "logs: $WORK" || rm -rf "$WORK"
exit "$FAIL"