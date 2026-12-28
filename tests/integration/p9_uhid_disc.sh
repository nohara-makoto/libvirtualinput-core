#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3c: virtual UHID discovery (environment-agnostic).
#
# A real /dev/uhid may or may not exist (CI runners have one).  We compare:
#   - VINPUT_MODE=off + preload  vs  no preload baseline  (must be identical)
#   - producer + virtual + deny  -> virtual UHID advertised
#   - consumer + virtual + deny  -> virtual NOT advertised, real NOT used
#   - consumer (no deny)         -> if real exists, it is the real node
#                                    (rdev major != 13), never the virtual one
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-uhid-disc.XXXXXX")"
SERVER_PID=""
cleanup() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
PROBE="$BUILD/uhid_discovery_test"
fail=0

field() { sed -n "s/.*$1=\([-0-9]*\).*/\1/p"; }

# 1) Baseline (no preload) vs VINPUT_MODE=off (preload inert): must match.
base="$(env -u LD_PRELOAD "$PROBE")"
off="$(env LD_PRELOAD="$PRE" VINPUT_MODE=off VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny "$PROBE")"
echo "baseline: $base"
echo "off     : $off"
if [ "$base" = "$off" ]; then echo "PASS uhid-disc-off"; else echo "FAIL uhid-disc-off"; fail=1; fi

# 2) Producer + virtual + deny: virtual UHID advertised.
prod="$(env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny "$PROBE")"
echo "producer: $prod"
pa="$(echo "$prod" | field access)"; pc="$(echo "$prod" | field is_chr)"; po="$(echo "$prod" | field open)"
if [ "$pa" = 0 ] && [ "$pc" = 1 ] && [ "$po" = 1 ]; then echo "PASS uhid-disc-producer"; else echo "FAIL uhid-disc-producer"; fail=1; fi

# 3) Consumer + virtual + deny: virtual not advertised AND real not used.
cons="$(env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny "$PROBE")"
echo "consumer+deny: $cons"
ca="$(echo "$cons" | field access)"; cs="$(echo "$cons" | field stat)"; co="$(echo "$cons" | field open)"
if [ "$ca" != 0 ] && [ "$cs" != 0 ] && [ "$co" = 0 ]; then echo "PASS uhid-disc-consumer"; else echo "FAIL uhid-disc-consumer"; fail=1; fi

# 4) Consumer (no deny): never the virtual node.  If a real node exists it is
#    shown with rdev major != 13 (the virtual UHID uses major 13).
cons2="$(env LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=allow "$PROBE")"
echo "consumer+allow: $cons2"
c2s="$(echo "$cons2" | field stat)"; c2maj="$(echo "$cons2" | field rdevmaj)"
if [ "$c2s" = 0 ]; then
    if [ "$c2maj" != 13 ]; then echo "PASS uhid-disc-consumer-real"; else echo "FAIL uhid-disc-consumer-real (virtual leaked)"; fail=1; fi
else
    echo "PASS uhid-disc-consumer-real (no real node)"
fi

[ "$fail" -eq 0 ] && exit 0
exit 1