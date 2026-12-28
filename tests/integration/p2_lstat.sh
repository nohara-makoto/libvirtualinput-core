#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=off "$BUILD/lstat_test"
