#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3c: FD dup ownership + SIGKILL session reclaim.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-uhid-dup.XXXXXX")"
SERVER_PID=""; HOLDER_PID=""
cleanup() { [ -n "$HOLDER_PID" ] && kill "$HOLDER_PID" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
fail=0

# 1) dup/dup2/dup3/F_DUPFD keep the session alive until the last close.
env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_dup_test" >"$WORK/dup.out" 2>"$WORK/dup.err"
rc=$?; cat "$WORK/dup.out"; cat "$WORK/dup.err" >&2
if [ "$rc" -eq 0 ] && grep -q 'dup ok' "$WORK/dup.out"; then echo "PASS uhid-dup"; else echo "FAIL uhid-dup"; fail=1; fi

# 2) SIGKILL reclaim: holder fills all 64 slots, is killed, slots are freed.
env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_open_n" 64 hold >"$WORK/hold.out" 2>"$WORK/hold.err" &
HOLDER_PID=$!
ready=0; for _ in $(seq 1 200); do grep -q '^opened 64' "$WORK/hold.out" 2>/dev/null && { ready=1; break; }; sleep 0.05; done
if [ "$ready" != 1 ]; then echo "FAIL reclaim setup"; cat "$WORK/hold.err" >&2; fail=1; fi
kill -9 "$HOLDER_PID" 2>/dev/null; wait "$HOLDER_PID" 2>/dev/null; HOLDER_PID=""
sleep 0.3
env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BUILD/uhid_open_n" 64 >"$WORK/reopen.out" 2>"$WORK/reopen.err"
rc=$?; cat "$WORK/reopen.out"; cat "$WORK/reopen.err" >&2
if [ "$rc" -eq 0 ] && grep -q '^opened 64' "$WORK/reopen.out"; then echo "PASS uhid-reclaim"; else echo "FAIL uhid-reclaim"; fail=1; fi

if [ "$fail" -eq 0 ]; then exit 0; fi
exit 1