#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P2: real inotify must work with no daemon and no virtual watch.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-inoreal.XXXXXX")"
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/inotify_real" >"$WORK/out" 2>"$WORK/err"
rc=$?; cat "$WORK/out"; cat "$WORK/err" >&2
if [ "$rc" -eq 0 ]; then echo "PASS real inotify"; exit 0; fi
echo "FAIL real inotify"; exit 1