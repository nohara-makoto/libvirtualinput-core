#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
W="$(mktemp -d "${TMPDIR:-/tmp}/vinput-policy.XXXXXX")"
export XDG_RUNTIME_DIR="$W/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/d.log" 2>&1 & DPID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_UINPUT_POLICY=gamepad-only "$BUILD/uinput_policy_test"
rc=$?
kill "$DPID" 2>/dev/null || true; rm -rf "$W"
exit "$rc"
