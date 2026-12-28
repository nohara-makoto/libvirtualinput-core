#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P9 Stage2: with VINPUT_MODE=virtual but NO broker, the monitor must fall back
# to the real netlink monitor so udev_monitor_get_fd() returns a valid FD (>= 0)
# instead of a dangling -1.  No virtual device is present (broker absent).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-udev-nobroker.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"
# Point at a socket that does not exist -> broker absent.
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" \
    VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/udevscan" real >"$WORK/out" 2>"$WORK/err"
rc=$?
cat "$WORK/out"; cat "$WORK/err" >&2
fd=$(sed -n 's/^monitor_fd=//p' "$WORK/out")
if [ "$rc" -eq 0 ] && grep -q 'udevscan ok' "$WORK/out" \
   && [ -n "$fd" ] && [ "$fd" -ge 0 ] 2>/dev/null; then
    echo "PASS udev-nobroker"
    exit 0
fi
echo "FAIL udev-nobroker"
exit 1