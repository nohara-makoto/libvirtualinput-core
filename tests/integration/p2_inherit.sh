#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P2: LD_PRELOAD inheritance fork/exec and 32/64 basic.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
FAIL=0
W="$(mktemp -d "${TMPDIR:-/tmp}/vinput-inherit.XXXXXX")"
export XDG_RUNTIME_DIR="$W/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/d.log" 2>&1 & DPID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer "$BUILD/t22h_producer" >"$W/p.log" 2>&1 & PPID2=$!
for _ in $(seq 1 100); do grep -q '^READY$' "$W/p.log" 2>/dev/null && break; sleep 0.05; done
out=$(LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer "$BUILD/inherit_test" "$BUILD/evbit_test" /dev/input/event1000 2>&1)
echo "$out"
echo "$out" | grep -q 'evbit ok' && echo "PASS fork/exec child open" || { echo "FAIL fork/exec inherit"; FAIL=1; }
if [ -x "$ROOT/build32/evread" ]; then
    file "$ROOT/build32/evread" | grep -q 'ELF 32-bit' && echo "PASS i386 artifact" || { echo "FAIL i386 artifact"; FAIL=1; }
else
    echo "SKIP i386 artifact"
fi
kill "$PPID2" "$DPID" 2>/dev/null || true
rm -rf "$W"
exit "$FAIL"