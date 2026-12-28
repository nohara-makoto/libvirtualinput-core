#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3c: concurrent writes on dup'd UHID FDs must be serialized.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-uhid-conc.XXXXXX")"
SERVER_PID=""
cleanup() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" \
    VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_concurrent_test" >"$WORK/out" 2>"$WORK/err"
rc=$?
cat "$WORK/out"; cat "$WORK/err" >&2
if [ "$rc" -eq 0 ] && grep -q 'concurrent ok' "$WORK/out"; then echo "PASS uhid-concurrent"; exit 0; fi
echo "FAIL uhid-concurrent"; exit 1