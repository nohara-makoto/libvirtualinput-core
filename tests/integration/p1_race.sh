#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P1: T31 (fd races) and T32 (constructor reentrancy).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-race.XXXXXX")"
SERVER_PID=""
FAIL=0

cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

export XDG_RUNTIME_DIR="$WORK/run"
mkdir -m 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"

"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 100); do
    [ -S "$VINPUT_SOCKET" ] && break
    sleep 0.05
done

# T32: the early constructor runs before the preload's constructor.
LD_PRELOAD="$BUILD/early.so:$BUILD/libvinput-preload.so" VINPUT_MODE=off \
    sh -c "cat /etc/hostname" >/dev/null 2>"$WORK/early.err"
if [ $? -eq 0 ]; then echo "PASS early constructor"; else echo "FAIL early constructor"; FAIL=1; fi

# T31: concurrent ordinary and virtual descriptor operations.
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=both \
    "$BUILD/race" >"$WORK/race.out" 2>"$WORK/race.err"
if [ $? -eq 0 ]; then echo "PASS fd race"; else echo "FAIL fd race"; FAIL=1; fi

exit "$FAIL"