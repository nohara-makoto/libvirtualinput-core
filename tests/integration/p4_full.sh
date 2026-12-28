#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P4 full automated integration & stability test.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
LIBVIRTUALHID="${LIBVIRTUALHID_DIR:-/tmp/opencode/libvirtualhid}"
PINNED_SHA="018be465914582decc68f089157a536f981473a9"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-p4full.XXXXXX")"
SERVER_PID=""
P1=""
P2=""
C=""
FAIL=0

cleanup() {
    [ -n "$C" ] && kill -9 "$C" 2>/dev/null || true
    [ -n "$P2" ] && kill -9 "$P2" 2>/dev/null || true
    [ -n "$P1" ] && kill -9 "$P1" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

start_daemon() {
    export XDG_RUNTIME_DIR="$WORK/run"
    mkdir -p -m 700 "$XDG_RUNTIME_DIR"
    export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
    "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >>"$WORK/daemon.log" 2>&1 &
    SERVER_PID=$!
    for _ in $(seq 1 200); do
        [ -S "$VINPUT_SOCKET" ] && return 0
        sleep 0.05
    done
    return 1
}

stop_daemon() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
    SERVER_PID=""
    sleep 0.2
}

export PATH="$ROOT/target/debug:$PATH"
start_daemon || { echo "FAIL daemon"; exit 1; }
base_fds=$(ls "/proc/$SERVER_PID/fd" 2>/dev/null | wc -l)
base_rss=$(awk '/VmRSS/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)
base_thr=$(awk '/Threads/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)

# 1. Unmodified libvirtualhid gamepad_adapter (x360) + FF upload/play/stop/erase
if [ ! -x "$LIBVIRTUALHID/build/examples/gamepad_adapter" ]; then
    echo "SKIP p4_full: libvirtualhid gamepad_adapter not built at $LIBVIRTUALHID"
    exit 77
fi
if [ -d "$LIBVIRTUALHID/.git" ]; then
    actual=$(git -C "$LIBVIRTUALHID" rev-parse HEAD)
    [ "$actual" = "$PINNED_SHA" ] || { echo "FAIL upstream SHA $actual"; exit 1; }
fi
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    VINPUT_REAL_INPUT=deny \
    timeout 90 "$LIBVIRTUALHID/build/examples/gamepad_adapter" x360 --hold-seconds 60 \
    >"$WORK/adapter.log" 2>&1 &
P1=$!
sleep 0.6
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny "$BUILD/evread" /dev/input/event1000 128 >"$WORK/ev.out" 2>"$WORK/ev.err"
ev_rc=$?
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny "$BUILD/t22c_consumer" /dev/input/event1000 >"$WORK/ff.out" 2>"$WORK/ff.err"
ff_rc=$?
wait "$P1"; p1_rc=$?
P1=""
sleep 0.2
"$ROOT/target/debug/vinputctl" list --json >"$WORK/list1.json" 2>/dev/null || true

[ "$p1_rc" -eq 0 ] && echo "PASS libvirtualhid gamepad producer exit" || { echo "FAIL libvirtualhid gamepad producer exit"; FAIL=1; }
[ "$ev_rc" -eq 0 ] && grep -q 'event type=1 code=304 value=1' "$WORK/ev.out" && echo "PASS libvirtualhid BTN_SOUTH" || { echo "FAIL libvirtualhid BTN_SOUTH"; FAIL=1; }
[ "$ff_rc" -eq 0 ] && grep -qx 'SFF 0' "$WORK/ff.out" && grep -qx 'PLAY 0 1' "$WORK/ff.out" && grep -qx 'STOP 0 0' "$WORK/ff.out" && echo "PASS libvirtualhid FF upload/play/stop" || { echo "FAIL libvirtualhid FF"; cat "$WORK/ff.err" >&2; FAIL=1; }
z_vals=$(grep 'event type=3 code=2 value=' "$WORK/ev.out" | sed 's/.*value=//' | sort -u | wc -l)
rz_vals=$(grep 'event type=3 code=5 value=' "$WORK/ev.out" | sed 's/.*value=//' | sort -u | wc -l)
if [ "$z_vals" -ge 2 ] && [ "$rz_vals" -ge 2 ]; then
    echo "PASS libvirtualhid triggers (ABS_Z=$z_vals ABS_RZ=$rz_vals)"
else
    echo "FAIL libvirtualhid triggers (ABS_Z=$z_vals ABS_RZ=$rz_vals)"; FAIL=1
fi
grep -q 'rumble 24576 4096' "$WORK/adapter.log" && grep -q 'rumble 0 0' "$WORK/adapter.log" && echo "PASS libvirtualhid rumble callback" || { echo "FAIL libvirtualhid rumble callback"; FAIL=1; }
if jq -e '.devices | length == 0' "$WORK/list1.json" >/dev/null 2>&1; then
    echo "PASS libvirtualhid gamepad removed"
else
    echo "FAIL libvirtualhid gamepad removed"; FAIL=1
fi
stop_daemon

# 2. Virtual keyboard + mouse uinput producer & consumer-side evdev event verification
start_daemon || { echo "FAIL daemon 2"; exit 1; }
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    VINPUT_REAL_INPUT=deny \
    "$BUILD/kbm_uinput_producer" >"$WORK/kbm.log" 2>&1 &
P1=$!
for _ in $(seq 1 100); do
    grep -q '^READY$' "$WORK/kbm.log" 2>/dev/null && break
    sleep 0.05
done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny "$BUILD/evread" /dev/input/event1000 4 >"$WORK/kev.out" 2>"$WORK/kev.err"
krc1=$?
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny "$BUILD/evread" /dev/input/event1002 4 >"$WORK/mev.out" 2>"$WORK/mev.err"
mrc1=$?
wait "$P1" 2>/dev/null || true
P1=""
[ "$krc1" -eq 0 ] && grep -qx 'event type=1 code=30 value=1' "$WORK/kev.out" && echo "PASS virtual keyboard consumer evdev (KEY_A=1)" || { echo "FAIL virtual keyboard consumer evdev"; cat "$WORK/kev.out" "$WORK/kev.err" >&2; FAIL=1; }
[ "$mrc1" -eq 0 ] && grep -qx 'event type=2 code=0 value=25' "$WORK/mev.out" && echo "PASS virtual mouse consumer evdev (REL_X=25)" || { echo "FAIL virtual mouse consumer evdev"; cat "$WORK/mev.out" "$WORK/mev.err" >&2; FAIL=1; }
stop_daemon

# 3. uinput producer + /dev/input listing + udev shim
start_daemon || { echo "FAIL daemon 3"; exit 1; }
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    VINPUT_REAL_INPUT=deny "$BUILD/uinput_producer" >"$WORK/up.log" 2>&1 &
P2=$!
for _ in $(seq 1 100); do
    grep -q '^ready$' "$WORK/up.log" 2>/dev/null && break
    sleep 0.05
done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny "$BUILD/evread" /dev/input/event1000 3 >"$WORK/uev.out" 2>"$WORK/uev.err"
urc=$?
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny "$BUILD/dirlist" /dev/input >"$WORK/dir.out" 2>"$WORK/dir.err"
drc=$?
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-udev.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    "$BUILD/udevscan" >"$WORK/udev.out" 2>"$WORK/udev.err"
udev_rc=$?

wait "$P2"; prc=$?
P2=""

if "$ROOT/target/debug/vinputctl" list --json 2>/dev/null | jq -e '.devices | length == 0' >/dev/null 2>&1; then
    echo "PASS all devices cleaned up"
else
    echo "FAIL all devices cleaned up"; FAIL=1
fi
stop_daemon

[ "$urc" -eq 0 ] && grep -q 'event type=1 code=304 value=0' "$WORK/uev.out" && echo "PASS uinput producer evdev read" || { echo "FAIL uinput producer evdev read"; cat "$WORK/uev.out" "$WORK/uev.err" >&2; FAIL=1; }
[ "$prc" -eq 0 ] && grep -qx 'done' "$WORK/up.log" && echo "PASS uinput producer lifecycle" || { echo "FAIL uinput producer lifecycle"; cat "$WORK/up.log" >&2; FAIL=1; }
[ "$drc" -eq 0 ] && grep -q 'event1000' "$WORK/dir.out" && echo "PASS /dev/input listing" || { echo "FAIL /dev/input listing"; cat "$WORK/dir.out" "$WORK/dir.err" >&2; FAIL=1; }
[ "$udev_rc" -eq 0 ] && grep -q 'event1000' "$WORK/udev.out" && echo "PASS udev shim enumeration" || { echo "FAIL udev shim enumeration"; cat "$WORK/udev.out" "$WORK/udev.err" >&2; FAIL=1; }

echo "resource usage: base(fds=$base_fds rss=${base_rss}KB thr=$base_thr)"
[ "$FAIL" -ne 0 ] && echo "logs: $WORK" || rm -rf "$WORK"
exit "$FAIL"