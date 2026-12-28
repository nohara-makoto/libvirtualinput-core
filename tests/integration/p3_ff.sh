#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P3a: FF_RUMBLE via evdev.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-ff.XXXXXX")"
SERVER_PID=""
cleanup() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=both \
    "$BUILD/ff_test" >"$WORK/out" 2>"$WORK/err"
rc=$?; cat "$WORK/out"; cat "$WORK/err" >&2
if [ "$rc" -eq 0 ] && grep -q 'ff ok' "$WORK/out"; then echo "PASS ff"; else echo "FAIL ff"; cat "$WORK/err" >&2; exit 1; fi

# Producer crash must remove its device.
"$BUILD/producer" 400 >"$WORK/p2.log" 2>&1 & P=$!
for _ in $(seq 1 100); do grep -q '^ready ' "$WORK/p2.log" 2>/dev/null && break; sleep 0.05; done
kill -9 "$P" 2>/dev/null || true; wait "$P" 2>/dev/null || true
sleep 0.2
if "$ROOT/target/debug/vinputctl" list --json 2>/dev/null | grep -q '"devices": \[\]'; then
    echo "PASS producer crash cleanup"
else
    echo "FAIL producer crash cleanup"; exit 1
fi
exit 0