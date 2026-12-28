#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# T22e RED: producer crash isolation between two devices.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-t22e.XXXXXX")"; SERVER_PID=""; P1=""; P2=""; C1=""; C2=""; FAIL=0
cleanup() { [ -n "$C1" ] && kill -9 "$C1" 2>/dev/null || true; [ -n "$C2" ] && kill -9 "$C2" 2>/dev/null || true; [ -n "$P1" ] && kill -9 "$P1" 2>/dev/null || true; [ -n "$P2" ] && kill -9 "$P2" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; wait 2>/dev/null || true; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
: >"$WORK/c1"; : >"$WORK/c2"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done

LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22e_producer" "$WORK/c1" >"$WORK/p1.log" 2>&1 & P1=$!
for _ in $(seq 1 200); do grep -q '^READY$' "$WORK/p1.log" 2>/dev/null && break; kill -0 "$P1" 2>/dev/null || break; sleep 0.05; done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22e_producer" "$WORK/c2" >"$WORK/p2.log" 2>&1 & P2=$!
for _ in $(seq 1 200); do grep -q '^READY$' "$WORK/p2.log" 2>/dev/null && break; kill -0 "$P2" 2>/dev/null || break; sleep 0.05; done

if ! grep -q '^READY$' "$WORK/p1.log" 2>/dev/null || ! grep -q '^READY$' "$WORK/p2.log" 2>/dev/null; then
    echo "FAIL producers ready"; FAIL=1
else
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer timeout 10 "$BUILD/t22e_consumer" /dev/input/event1000 >"$WORK/c1.out" 2>&1 & C1=$!
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer timeout 10 "$BUILD/t22e_consumer" /dev/input/event1002 >"$WORK/c2.out" 2>&1 & C2=$!
    for _ in $(seq 1 200); do
        grep -q '^BEGIN ' "$WORK/p1.log" 2>/dev/null && grep -q '^BEGIN ' "$WORK/p2.log" 2>/dev/null && break
        kill -0 "$C1" 2>/dev/null || break
        sleep 0.05
    done
    if grep -q '^BEGIN ' "$WORK/p1.log" 2>/dev/null && grep -q '^BEGIN ' "$WORK/p2.log" 2>/dev/null; then
        echo "PASS both BEGIN"
    else
        echo "FAIL both BEGIN"; FAIL=1
    fi

    kill -9 "$P1" 2>/dev/null; P1=""
    echo end >"$WORK/c2"

    t0=$(date +%s%N)
    for _ in $(seq 1 100); do kill -0 "$C1" 2>/dev/null || break; sleep 0.05; done
    if kill -0 "$C1" 2>/dev/null; then kill -9 "$C1"; c1rc=124; else wait "$C1"; c1rc=$?; fi
    t1=$(date +%s%N); C1=""
    for _ in $(seq 1 200); do kill -0 "$C2" 2>/dev/null || break; sleep 0.05; done
    if kill -0 "$C2" 2>/dev/null; then kill -9 "$C2"; c2rc=124; else wait "$C2"; c2rc=$?; fi
    C2=""

    elapsed_ms=$(( (t1 - t0) / 1000000 ))
    if [ "$c1rc" -ne 0 ] && [ "$elapsed_ms" -lt 500 ]; then
        echo "PASS crashed producer fast (${elapsed_ms}ms)"
    else
        echo "FAIL crashed producer fast (rc=$c1rc ${elapsed_ms}ms)"; FAIL=1
    fi
    if [ "$c2rc" -eq 0 ] && grep -q '^SFF ' "$WORK/c2.out"; then
        echo "PASS other device"
    else
        echo "FAIL other device"; cat "$WORK/c2.out" >&2; FAIL=1
    fi

    "$ROOT/target/debug/vinputctl" list --json >"$WORK/list.json" 2>/dev/null || true
    p1id=1
    p2id=2
    if jq -e --argjson id "$p1id" 'any(.devices[]; .id == $id)' "$WORK/list.json" >/dev/null 2>&1; then p1gone=0; else p1gone=1; fi
    if jq -e --argjson id "$p2id" 'any(.devices[]; .id == $id)' "$WORK/list.json" >/dev/null 2>&1; then p2present=1; else p2present=0; fi
    if [ "$p1gone" -eq 1 ] && [ "$p2present" -eq 1 ]; then
        echo "PASS p1 removed p2 remains"
    else
        echo "FAIL p1 removed p2 remains"; cat "$WORK/list.json" >&2; FAIL=1
    fi
    echo end >"$WORK/c2"
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer timeout 5 "$BUILD/t22e_consumer" /dev/input/event1002 >"$WORK/c2b.out" 2>&1
    grep -q '^SFF ' "$WORK/c2b.out" && echo "PASS p2 extra upload" || { echo "FAIL p2 extra upload"; FAIL=1; }
    echo quit >"$WORK/c2"
fi
kill -9 "$P2" 2>/dev/null; P2=""
[ "$FAIL" -ne 0 ] && echo "logs: $WORK" || rm -rf "$WORK"
exit "$FAIL"