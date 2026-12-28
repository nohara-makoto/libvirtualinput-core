#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# T22h: consumer disconnect pending cleanup and fast slot reuse.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-t22h.XXXXXX")"; SERVER_PID=""; P=""; C=""; FAIL=0; crc=0; prc=0
cleanup() { [ -n "$C" ] && kill -9 "$C" 2>/dev/null || true; [ -n "$P" ] && kill -9 "$P" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; wait 2>/dev/null || true; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
: >"$WORK/ctl"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22h_producer" "$WORK/ctl" >"$WORK/p.log" 2>&1 & P=$!
for _ in $(seq 1 200); do grep -q '^READY$' "$WORK/p.log" 2>/dev/null && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer "$BUILD/t22h_consumer" /dev/input/event1000 >"$WORK/c1.out" 2>&1 & C=$!
for _ in $(seq 1 200); do grep -q '^BEGIN ' "$WORK/p.log" 2>/dev/null && break; sleep 0.05; done
t0=$(date +%s%N)
kill -9 "$C" 2>/dev/null; wait "$C" 2>/dev/null || true; C=""
# Give the daemon time to notice the disconnect and reclaim the pending request.
for _ in $(seq 1 100); do grep -q 'reclaim did=' "$WORK/daemon.log" 2>/dev/null && break; sleep 0.05; done
t1=$(date +%s%N); ms=$(( (t1-t0)/1000000 ))
# Late END for the first request must be rejected with ENOENT.
echo late >"$WORK/ctl"
for _ in $(seq 1 100); do grep -q 'LATE_REJECTED' "$WORK/p.log" 2>/dev/null && break; sleep 0.05; done
grep -qx 'LATE_REJECTED 2' "$WORK/p.log" && echo "PASS late END rejected" || { echo "FAIL late END rejected"; FAIL=1; }
# Second consumer must get effect id 0.
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer "$BUILD/t22h_consumer" /dev/input/event1000 >"$WORK/c2.out" 2>&1 & C=$!
for _ in $(seq 1 100); do [ "$(grep -c '^BEGIN ' "$WORK/p.log")" -ge 2 ] && break; sleep 0.05; done
echo end >"$WORK/ctl"
for _ in $(seq 1 100); do kill -0 "$C" 2>/dev/null || break; sleep 0.05; done
if kill -0 "$C" 2>/dev/null; then kill -9 "$C"; crc=124; else wait "$C"; crc=$?; fi
C=""
grep -qx 'SFF 0' "$WORK/c2.out" && [ "$crc" -eq 0 ] && [ "$ms" -lt 500 ] && echo "PASS slot reused ${ms}ms" || { echo "FAIL slot reused ${ms}ms"; cat "$WORK/c2.out" >&2; FAIL=1; }
if kill -0 "$P" 2>/dev/null; then kill -9 "$P"; prc=124; else wait "$P"; prc=$?; fi
P=""
grep -qx 'DONE' "$WORK/p.log" && [ "$prc" -eq 0 ] && echo "PASS producer exit" || { echo "FAIL producer exit"; FAIL=1; }
[ "$FAIL" -ne 0 ] && echo "logs: $WORK" || rm -rf "$WORK"
exit "$FAIL"