#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P9: broker-disconnect monitor fallback (error injection).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-monitor-fb.XXXXXX")"
SERVER_PID=""
cleanup() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" \
    VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/monitor_fallback_test" >"$WORK/out" 2>"$WORK/err" &
TOOL_PID=$!
for _ in $(seq 1 100); do grep -q '^ready' "$WORK/out" 2>/dev/null && break; sleep 0.05; done
kill "$SERVER_PID" 2>/dev/null; SERVER_PID=""; wait "$TOOL_PID" 2>/dev/null; rc=$?
cat "$WORK/out"; cat "$WORK/err" >&2
if [ "$rc" -eq 0 ] && grep -q 'fallback ok' "$WORK/out"; then echo "PASS monitor-fallback"; exit 0; fi
echo "FAIL monitor-fallback"; exit 1