#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# P0 baseline: prove the extracted input-interposer works without the
# Selkies backend.  Builds the legacy readers, starts tests/legacy/gpserver.py
# on a private socket directory, and reads the virtual joydev and evdev nodes
# through LD_PRELOAD.
#
# Usage: tests/legacy/run-baseline.sh [REPORT_PATH]
# Exit status: 0 only if every check passes.

set -euo pipefail

PINNED_SHA="b943f6b8dc902c30a9fddc710b63af46a6851bbf"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
REPORT="${1:-}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-baseline.XXXXXX")"
SOCK_DIR="$WORK/sock"
SERVER_PID=""

cleanup() {
    if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
        kill "$SERVER_PID" 2>/dev/null || true
        wait "$SERVER_PID" 2>/dev/null || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

pass=0
fail=0
declare -a LINES

record() { # record STATUS NAME DETAIL
    LINES+=("| $1 | $2 | $3 |")
    if [ "$1" = "PASS" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); fi
}

if [ ! -f "$ROOT/compat/selkies/build/$PINNED_SHA/selkies_input_interposer.so" ]; then
    "$ROOT/compat/selkies/extract.sh" >/dev/null
fi
INTERPOSER="$ROOT/compat/selkies/build/$PINNED_SHA/selkies_input_interposer.so"

cc -O2 -Wall -Wextra -o "$WORK/jsread" "$HERE/jsread.c"
cc -O2 -Wall -Wextra -o "$WORK/evread" "$HERE/evread.c"
record PASS "build readers" "jsread/evread compiled"

mkdir -p "$SOCK_DIR"
chmod 700 "$SOCK_DIR"
SELKIES_JS_SOCKET_PATH="$SOCK_DIR" python3 "$HERE/gpserver.py" \
    --socket-dir "$SOCK_DIR" --slot 0 --duration 20 >"$WORK/server.log" 2>&1 &
SERVER_PID=$!

for _ in $(seq 1 100); do
    if [ -S "$SOCK_DIR/selkies_js0.sock" ] && [ -S "$SOCK_DIR/selkies_event1000.sock" ]; then
        break
    fi
    sleep 0.1
done

if [ -S "$SOCK_DIR/selkies_js0.sock" ] && [ -S "$SOCK_DIR/selkies_event1000.sock" ]; then
    record PASS "server sockets" "selkies_js0.sock + selkies_event1000.sock bound"
else
    record FAIL "server sockets" "sockets did not appear; see server.log"
fi

set +e
SELKIES_JS_SOCKET_PATH="$SOCK_DIR" LD_PRELOAD="$INTERPOSER" \
    "$WORK/jsread" /dev/input/js0 24 >"$WORK/jsread.out" 2>"$WORK/jsread.err"
js_rc=$?
SELKIES_JS_SOCKET_PATH="$SOCK_DIR" LD_PRELOAD="$INTERPOSER" \
    "$WORK/evread" /dev/input/event1000 8 >"$WORK/evread.out" 2>"$WORK/evread.err"
ev_rc=$?
set -e

if [ "$js_rc" -eq 0 ] && grep -q "name=Microsoft X-Box 360 pad" "$WORK/jsread.out" \
    && [ "$(grep -c '^event ' "$WORK/jsread.out")" -ge 8 ]; then
    record PASS "joydev read" "JSIOCG* + $(grep -c '^event ' "$WORK/jsread.out") js_event records"
else
    record FAIL "joydev read" "rc=$js_rc $(tr '\n' ' ' <"$WORK/jsread.err")"
fi

if [ "$ev_rc" -eq 0 ] && grep -q "name=Microsoft X-Box 360 pad" "$WORK/evread.out" \
    && [ "$(grep -c '^event ' "$WORK/evread.out")" -ge 8 ]; then
    record PASS "evdev read" "EVIOCG* + $(grep -c '^event ' "$WORK/evread.out") input_event records"
else
    record FAIL "evdev read" "rc=$ev_rc $(tr '\n' ' ' <"$WORK/evread.err")"
fi

# The interposer must leave ordinary file I/O alone under the same preload.
echo "plain" >"$WORK/plain.txt"
set +e
SELKIES_JS_SOCKET_PATH="$SOCK_DIR" LD_PRELOAD="$INTERPOSER" \
    sh -c "cat '$WORK/plain.txt' >'$WORK/plain.out' 2>'$WORK/plain.err'"
plain_rc=$?
set -e
if [ "$plain_rc" -eq 0 ] && [ "$(cat "$WORK/plain.out")" = "plain" ]; then
    record PASS "passthrough" "regular file read unchanged under preload"
else
    record FAIL "passthrough" "rc=$plain_rc $(tr '\n' ' ' <"$WORK/plain.err")"
fi

{
    echo "# P0 legacy-IPC baseline"
    echo
    echo "- date: $(date -Is)"
    echo "- host: $(uname -srmo)"
    echo "- pinned commit: $PINNED_SHA"
    echo "- interposer: $INTERPOSER"
    echo "- result: $pass passed, $fail failed"
    echo
    echo "| status | check | detail |"
    echo "|---|---|---|"
    printf '%s\n' "${LINES[@]}"
    echo
    echo "## reader output (joydev)"
    echo '```'
    cat "$WORK/jsread.out"
    echo '```'
    echo
    echo "## reader output (evdev)"
    echo '```'
    cat "$WORK/evread.out"
    echo '```'
} >"${REPORT:-$WORK/report.md}"

if [ -n "$REPORT" ]; then
    echo "report written to $REPORT"
else
    cat "$WORK/report.md"
fi

[ "$fail" -eq 0 ]