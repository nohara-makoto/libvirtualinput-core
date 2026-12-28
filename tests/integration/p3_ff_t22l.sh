#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# T22l: ff_effects_max=10.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-t22l.XXXXXX")"
SERVER_PID=""; P=""; C=""; FAIL=0
cleanup() { [ -n "$C" ] && kill -9 "$C" 2>/dev/null || true; [ -n "$P" ] && kill -9 "$P" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; wait 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22l_producer" >"$WORK/p.log" 2>&1 & P=$!
for _ in $(seq 1 200); do grep -q '^READY$' "$WORK/p.log" 2>/dev/null && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer "$BUILD/t22l_consumer" /dev/input/event1000 >"$WORK/c.out" 2>&1 & C=$!
for _ in $(seq 1 400); do kill -0 "$C" 2>/dev/null || break; sleep 0.05; done
if kill -0 "$C" 2>/dev/null; then kill -9 "$C"; crc=124; else wait "$C"; crc=$?; fi
C=""
[ "$crc" -eq 0 ] && grep -qx 'effects10 ok' "$WORK/c.out" && echo "PASS effects10" || { echo "FAIL effects10"; cat "$WORK/c.out" >&2; FAIL=1; }
kill "$P" 2>/dev/null || true; P=""
exit "$FAIL"