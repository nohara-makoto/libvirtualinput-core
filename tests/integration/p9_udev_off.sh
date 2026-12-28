#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P9 Stage2: VINPUT_MODE=off must be a FULL passthrough to the real libudev.
# A virtual pad exists (producer running) but must NOT be enumerated, and the
# monitor FD must be a valid real netlink FD (>= 0).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-udev-off.XXXXXX")"
SERVER_PID=""; PRODUCER_PID=""
cleanup() { [ -n "$PRODUCER_PID" ] && kill "$PRODUCER_PID" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
"$BUILD/producer" 400 >"$WORK/producer.log" 2>&1 & PRODUCER_PID=$!
for _ in $(seq 1 100); do grep -q '^ready ' "$WORK/producer.log" 2>/dev/null && break; sleep 0.05; done
# OFF mode: both interposers preloaded, but virtual disabled.
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" \
    VINPUT_MODE=off VINPUT_ROLE=consumer \
    "$BUILD/udevscan" real >"$WORK/out" 2>"$WORK/err"
rc=$?
cat "$WORK/out"; cat "$WORK/err" >&2
fd=$(sed -n 's/^monitor_fd=//p' "$WORK/out")
if [ "$rc" -eq 0 ] && grep -q 'udevscan ok' "$WORK/out" \
   && [ -n "$fd" ] && [ "$fd" -ge 0 ] 2>/dev/null \
   && ! grep -q '^virtual ' "$WORK/out"; then
    echo "PASS udev-off"
    exit 0
fi
echo "FAIL udev-off"
exit 1