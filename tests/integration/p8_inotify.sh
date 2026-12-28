#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P8-1: inotify lifecycle under the preload.
#   - no preload (baseline; ASan runtime only if VINPUT_LD_PRELOAD_PREFIX set)
#   - VINPUT_MODE unset
#   - VINPUT_MODE=off
#   - VINPUT_MODE=virtual (with broker)
#   - VINPUT_MODE=virtual (broker absent)
#   - secure-exec (setuid) binary unaffected
# Each must leave the inotify FD valid after inotify_rm_watch.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-p8inotify.XXXXXX")"
SERVER_PID=""
FAIL=0
cleanup() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; wait 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"

PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
BASE_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:-}"

check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (expected=[$2] actual=[$3])"; FAIL=1; fi; }

# 1. baseline (no libvinput; ASan runtime only if set)
env -u VINPUT_MODE ${BASE_PRELOAD:+LD_PRELOAD=$BASE_PRELOAD} "$BUILD/inotify_lifecycle" >"$WORK/base.out" 2>&1
check "baseline (no preload)" 0 $?

# 2. VINPUT_MODE unset (preload active, mode defaults off)
env -u VINPUT_MODE LD_PRELOAD="$PRELOAD" "$BUILD/inotify_lifecycle" >"$WORK/unset.out" 2>&1
check "VINPUT_MODE unset" 0 $?

# 3. VINPUT_MODE=off
env LD_PRELOAD="$PRELOAD" VINPUT_MODE=off "$BUILD/inotify_lifecycle" >"$WORK/off.out" 2>&1
check "VINPUT_MODE=off" 0 $?

# 4. VINPUT_MODE=virtual, broker absent
env LD_PRELOAD="$PRELOAD" VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny "$BUILD/inotify_lifecycle" >"$WORK/virt_nobroker.out" 2>&1
check "VINPUT_MODE=virtual (broker absent)" 0 $?

# 5. VINPUT_MODE=virtual, broker present
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
env LD_PRELOAD="$PRELOAD" VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny "$BUILD/inotify_lifecycle" >"$WORK/virt.out" 2>&1
check "VINPUT_MODE=virtual (broker)" 0 $?

# 6. secure-exec (setuid) binary must run unaffected (LD_PRELOAD ignored)
LD_PRELOAD="$PRELOAD" VINPUT_MODE=virtual /usr/bin/mount --version >"$WORK/mount.out" 2>&1
check "secure-exec setuid binary unaffected" 0 $?

[ "$FAIL" -ne 0 ] && { echo "logs: $WORK"; for f in "$WORK"/*.out; do echo "--- $f ---"; cat "$f" >&2; done; exit 1; }
rm -rf "$WORK"
exit 0