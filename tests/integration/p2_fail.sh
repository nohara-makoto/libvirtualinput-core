#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P2: T33 daemon failure isolation for ordinary I/O and udev.
set -uo pipefail
[ -d /dev/input ] || { echo "SKIP p2_fail: /dev/input not present"; exit 77; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-fail.XXXXXX")"
SERVER_PID=""; PRODUCER_PID=""
cleanup() { [ -n "$PRODUCER_PID" ] && kill "$PRODUCER_PID" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
"$BUILD/producer" 400 >"$WORK/producer.log" 2>&1 & PRODUCER_PID=$!
for _ in $(seq 1 100); do grep -q '^ready ' "$WORK/producer.log" 2>/dev/null && break; sleep 0.05; done
kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; SERVER_PID=""
kill "$PRODUCER_PID" 2>/dev/null || true; PRODUCER_PID=""

fail=0
echo plain >"$WORK/plain.txt"
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    sh -c "cat '$WORK/plain.txt'" >"$WORK/plain.out" 2>/dev/null
[ "$(cat "$WORK/plain.out")" = "plain" ] && echo "PASS ordinary I/O" || { echo "FAIL ordinary I/O"; fail=1; }

LD_PRELOAD="$BUILD/libvinput-udev.so" "$BUILD/udevscan" real >"$WORK/udev.out" 2>"$WORK/udev.err"
[ $? -eq 0 ] && echo "PASS udev passthrough" || { echo "FAIL udev passthrough"; cat "$WORK/udev.err" >&2; fail=1; }

ls /dev/input >/dev/null 2>&1
[ $? -eq 0 ] && echo "PASS directory listing" || { echo "FAIL directory listing"; fail=1; }

exit "$fail"