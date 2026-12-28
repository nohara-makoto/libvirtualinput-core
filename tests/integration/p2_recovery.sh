#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P2: resource recovery after abnormal termination, isolated daemon/socket.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-recover.XXXXXX")"
SERVER_PID=""; P=""; FAIL=0
cleanup() { [ -n "$P" ] && kill -9 "$P" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill -9 "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/d.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22h_producer" >"$WORK/p.log" 2>&1 & P=$!
for _ in $(seq 1 100); do grep -q '^READY$' "$WORK/p.log" 2>/dev/null && break; sleep 0.05; done
fds_before=$(ls /proc/$SERVER_PID/fd 2>/dev/null | wc -l)
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer "$BUILD/evread" /dev/input/event1000 1 >"$WORK/c.out" 2>&1 & CPID=$!
sleep 0.2
kill -9 "$CPID" 2>/dev/null; wait "$CPID" 2>/dev/null || true
"$ROOT/target/debug/vinputctl" list --json 2>/dev/null | grep -q '"id"' && echo "PASS consumer crash device remains" || { echo "FAIL consumer crash"; FAIL=1; }
fds_after=$(ls /proc/$SERVER_PID/fd 2>/dev/null | wc -l)
[ "$fds_after" -le "$((fds_before + 1))" ] && echo "PASS consumer crash fd stable" || { echo "FAIL consumer crash fd"; FAIL=1; }
kill -9 "$P" 2>/dev/null; wait "$P" 2>/dev/null || true; P=""
sleep 0.2
if "$ROOT/target/debug/vinputctl" list --json 2>/dev/null | grep -q '"devices": \[\]'; then
    echo "PASS producer crash cleanup"
else
    echo "FAIL producer crash cleanup"; FAIL=1
fi
fds1=$(ls /proc/$SERVER_PID/fd 2>/dev/null | wc -l)
kill -9 "$SERVER_PID" 2>/dev/null
wait "$SERVER_PID" 2>/dev/null || true
if kill -0 "$SERVER_PID" 2>/dev/null; then echo "FAIL daemon alive"; FAIL=1; else echo "PASS daemon terminated"; fi
SERVER_PID=""
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/d2.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
"$ROOT/target/debug/vinputctl" list --json >/dev/null 2>&1 && echo "PASS restart" || { echo "FAIL restart"; FAIL=1; }
echo "daemon fds before kill=$fds1"
exit "$FAIL"