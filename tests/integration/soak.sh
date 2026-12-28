#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Soak (lifecycle): repeated 125 Hz runs with immediate failure detection.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DURATION="${1:-60}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-soak.XXXXXX")"
end=$(( $(date +%s) + DURATION ))
i=0
while [ "$(date +%s)" -lt "$end" ]; do
    i=$((i + 1))
    if ! "$HERE/p2_stability.sh" >"$WORK/run-$i.log" 2>&1; then
        echo "SOAK_FAIL run $i"
        cp -r "$WORK" "${WORK}-failed"
        exit 1
    fi
    if grep -q 'FAIL' "$WORK/run-$i.log"; then
        echo "SOAK_FAIL run $i"
        cp -r "$WORK" "${WORK}-failed"
        exit 1
    fi
    echo "run $i ok $(date -Is)"
done
echo "PASS soak $i runs"
rm -rf "$WORK"