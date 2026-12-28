#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# T22i: 17 timeouts then success on the same consumer handle.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-t22i.XXXXXX")"; SERVER_PID=""; P=""; C=""; FAIL=0; crc=0; prc=0
cleanup() { [ -n "$C" ] && kill -9 "$C" 2>/dev/null || true; [ -n "$P" ] && kill -9 "$P" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; wait 2>/dev/null || true; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
: >"$WORK/ctl"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22i_producer" "$WORK/ctl" >"$WORK/p.log" 2>&1 & P=$!
for _ in $(seq 1 200); do grep -q '^READY$' "$WORK/p.log" 2>/dev/null && break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer "$BUILD/t22i_consumer" /dev/input/event1000 >"$WORK/c.out" 2>&1 & C=$!
for i in $(seq 1 17); do
    for _ in $(seq 1 200); do [ "$(grep -c '^BEGIN ' "$WORK/p.log" 2>/dev/null)" -ge "$i" ] && break; sleep 0.05; done
    echo timeout >"$WORK/ctl"
done
for _ in $(seq 1 200); do [ "$(grep -c '^BEGIN ' "$WORK/p.log" 2>/dev/null)" -ge 18 ] && break; sleep 0.05; done
echo end >"$WORK/ctl"
for _ in $(seq 1 400); do kill -0 "$C" 2>/dev/null || break; sleep 0.05; done
if kill -0 "$C" 2>/dev/null; then kill -9 "$C"; crc=124; else wait "$C"; crc=$?; fi
C=""
[ "$crc" -eq 0 ] && grep -qx 'SFF 0' "$WORK/c.out" && echo "PASS 18th upload id0" || { echo "FAIL 18th upload id0"; cat "$WORK/c.out" >&2; FAIL=1; }
[ "$(grep -c '^TIMEOUT$' "$WORK/p.log")" -eq 17 ] && echo "PASS 17 timeouts" || { echo "FAIL 17 timeouts"; FAIL=1; }
if kill -0 "$P" 2>/dev/null; then kill -9 "$P"; prc=124; else wait "$P"; prc=$?; fi
P=""
[ "$prc" -eq 0 ] && echo "PASS producer exit" || { echo "FAIL producer exit"; FAIL=1; }
[ "$FAIL" -ne 0 ] && echo "logs: $WORK" || rm -rf "$WORK"
exit "$FAIL"