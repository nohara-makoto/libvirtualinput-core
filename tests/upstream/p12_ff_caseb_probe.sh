#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P12 upstream vibration case-B proof of concept.
# Compiles (without linking against libvirtualhid) and runs
# tests/upstream/switch_rumble_decode_probe.cpp, which validates:
#   * kernel golden 8 vectors (left=strong / right=weak independence)
#   * native HD-Rumble vector (low/high = 22251/5213 preserved)
#   * per-side 4 components + legacy 2-motor opt-in conversion
#   * invalid report detection (nullopt on malformed reports)
#
# Exit 0 = all checks passed; 1 = failure.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SRC="$ROOT/tests/upstream/switch_rumble_decode_probe.cpp"
OUT="${P12_PROBE_OUT:-$(mktemp)}"

CXX="${CXX:-c++}"

if ! "$CXX" -std=c++23 -O2 "$SRC" -o "$OUT"; then
    echo "FAIL: p12_ff_caseb_probe: compile failed" >&2
    exit 1
fi

if ! "$OUT"; then
    echo "FAIL: p12_ff_caseb_probe: execution failed" >&2
    rm -f "$OUT"
    exit 1
fi

rm -f "$OUT"
echo "PASS: p12_ff_caseb_probe"
exit 0
