#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P11: kernel FF timing via preload evdev path (delay/length0/repeat/stop).
# Reference: Linux v6.12 ff-memless.c. Tool: ff_kernel_timing_test.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-ffkt.XXXXXX")"
SERVER_PID=""
cleanup() { local rc=$?; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; [ -n "${KEEP_FFKT:-}" ] || rm -rf "$WORK"; return $rc; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=both \
    "$BUILD/ff_kernel_timing_test" >"$WORK/out" 2>"$WORK/err"
rc=$?; cat "$WORK/out"; cat "$WORK/err" >&2
if [ "$rc" -eq 0 ] && grep -q 'ff kernel timing ok' "$WORK/out"; then echo "PASS p3_ff_kernel_timing"; else echo "FAIL p3_ff_kernel_timing (logs in $WORK)"; KEEP_FFKT=1; exit 1; fi
