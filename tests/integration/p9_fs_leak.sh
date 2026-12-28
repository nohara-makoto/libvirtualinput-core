#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P9: LSan leak test for non-virtual scandir paths (virtual mode, no broker).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-fs-leak.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$WORK/control.sock" # broker absent on purpose
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" \
    VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/fs_leak_test" >"$WORK/out" 2>"$WORK/err"
rc=$?
cat "$WORK/out"; cat "$WORK/err" >&2
if [ "$rc" -eq 0 ] && grep -q 'leak probe ok' "$WORK/out"; then echo "PASS fs-leak"; exit 0; fi
echo "FAIL fs-leak"; exit 1