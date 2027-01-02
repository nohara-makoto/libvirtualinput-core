#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Test the AIO CPU runner's PID 1 environment extraction pipeline.  Uses a
# NUL-separated fake environ file; no container start.
set -eu

TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT

pipeline() {
    tr '\0' '\n' < "$TMP" \
        | grep -E '^(LVI_MODE|LVI_ENCODER|LVI_FINAL_MODE)=' \
        | cut -d= -f2- \
        | paste -sd'|' -
}

write_env() {
    python3 - "$TMP" "$@" <<'PY'
import sys
path = sys.argv[1]
pairs = sys.argv[2:]
with open(path, "wb") as f:
    for pair in pairs:
        f.write(pair.encode() + b"\0")
PY
}

write_env LVI_MODE=cpu LVI_ENCODER=libx264 LVI_FINAL_MODE=cpu PATH=/usr/bin
actual=$(pipeline)
[ "$actual" = "cpu|libx264|cpu" ] || {
    echo "PIPELINE_FULL_FAIL [$actual]"
    exit 1
}

write_env LVI_MODE=cpu LVI_ENCODER=libx264
actual=$(pipeline)
[ "$actual" != "cpu|libx264|cpu" ] || {
    echo "PIPELINE_MISSING_NOT_DETECTED [$actual]"
    exit 1
}

write_env LVI_MODE=gpu LVI_ENCODER=nvenc LVI_FINAL_MODE=gpu
actual=$(pipeline)
[ "$actual" != "cpu|libx264|cpu" ] || {
    echo "PIPELINE_WRONG_NOT_DETECTED [$actual]"
    exit 1
}

echo "PIPELINE_TEST_OK"
exit 0