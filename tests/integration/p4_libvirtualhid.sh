#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P4 GPU-free integration: libvirtualhid gamepad_adapter (unmodified) under preload.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LIBVIRTUALHID="${LIBVIRTUALHID_DIR:-/tmp/opencode/libvirtualhid}"
PINNED_SHA="018be465914582decc68f089157a536f981473a9"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-p4.XXXXXX")"
SERVER_PID=""; ADAPTER_PID=""; FAIL=0

cleanup() {
    [ -n "$ADAPTER_PID" ] && kill "$ADAPTER_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

if [ -d "$LIBVIRTUALHID/.git" ]; then
    actual=$(git -C "$LIBVIRTUALHID" rev-parse HEAD)
    [ "$actual" = "$PINNED_SHA" ] || { echo "FAIL upstream SHA $actual"; exit 1; }
fi

export XDG_RUNTIME_DIR="$WORK/run"
mkdir -m 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"

"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 200); do
    [ -S "$VINPUT_SOCKET" ] && break
    sleep 0.05
done

LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    VINPUT_REAL_INPUT=deny \
    timeout 90 "$LIBVIRTUALHID/build/examples/gamepad_adapter" x360 --hold-seconds 60 \
    >"$WORK/adapter.log" 2>&1 &
ADAPTER_PID=$!
sleep 0.6

LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny "$BUILD/evread" /dev/input/event1000 128 >"$WORK/ev.out" 2>"$WORK/ev.err"
ev_rc=$?
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny "$BUILD/t22c_consumer" /dev/input/event1000 >"$WORK/ff.out" 2>"$WORK/ff.err"
ff_rc=$?

wait "$ADAPTER_PID"; adapter_rc=$?
ADAPTER_PID=""
sleep 0.2
if ! "$ROOT/target/debug/vinputctl" list --json >"$WORK/list.json" 2>"$WORK/list.err"; then
    echo "FAIL vinputctl"; cat "$WORK/list.err" >&2; FAIL=1
fi

[ "$adapter_rc" -eq 0 ] && echo "PASS producer exit" || { echo "FAIL producer exit"; FAIL=1; }
[ "$ev_rc" -eq 0 ] && grep -q 'event type=1 code=304 value=1' "$WORK/ev.out" && echo "PASS input events" || { echo "FAIL input events"; FAIL=1; }
[ "$ff_rc" -eq 0 ] && grep -qx 'SFF 0' "$WORK/ff.out" && grep -qx 'PLAY 0 1' "$WORK/ff.out" && grep -qx 'STOP 0 0' "$WORK/ff.out" && echo "PASS FF roundtrip" || { echo "FAIL FF roundtrip"; cat "$WORK/ff.err" >&2; FAIL=1; }
z_vals=$(grep 'event type=3 code=2 value=' "$WORK/ev.out" | sed 's/.*value=//' | sort -u | wc -l)
rz_vals=$(grep 'event type=3 code=5 value=' "$WORK/ev.out" | sed 's/.*value=//' | sort -u | wc -l)
if [ "$z_vals" -ge 2 ] && [ "$rz_vals" -ge 2 ]; then echo "PASS axis event (ABS_Z=$z_vals ABS_RZ=$rz_vals)"; else echo "FAIL axis event (ABS_Z=$z_vals ABS_RZ=$rz_vals)"; FAIL=1; fi
grep -q 'rumble 24576 4096' "$WORK/adapter.log" && grep -q 'rumble 0 0' "$WORK/adapter.log" && echo "PASS rumble callback" || { echo "FAIL rumble callback"; FAIL=1; }
if jq -e '.devices | length == 0' "$WORK/list.json" >/dev/null 2>&1; then
    echo "PASS device removed"
else
    echo "FAIL device removed"; cat "$WORK/list.json" >&2; FAIL=1
fi

echo "--- adapter ---"; cat "$WORK/adapter.log"
echo "--- evread ---"; head -8 "$WORK/ev.out"
echo "--- ff ---"; cat "$WORK/ff.out"
[ "$FAIL" -ne 0 ] && echo "logs: $WORK" || rm -rf "$WORK"
exit "$FAIL"