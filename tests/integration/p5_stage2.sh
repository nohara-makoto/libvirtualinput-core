#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P5 stage-2 acceptance test: unmodified-equivalent uinput producer attaches to
# persistent logical devices; consumer FD survives producer restart; held
# keys/buttons are released on disconnect; no dynamic fallback on attach
# failure; 100+ reconnects do not leak FDs/memory.
#
# Independent socket / work dir; never touches existing environments.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-p5stage2.XXXXXX")"
SERVER_PID=""
P1=""
C1=""
FAIL=0

cleanup() {
    [ -n "$C1" ] && kill -9 "$C1" 2>/dev/null || true
    [ -n "$P1" ] && kill -9 "$P1" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

export PATH="$ROOT/target/debug:$PATH"
export LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
export VINPUT_MODE=virtual
export VINPUT_REAL_INPUT=deny
# Bound ASan's freed-memory quarantine so RSS reflects real retention, not
# allocator caching (otherwise sanitizer runs show false RSS growth).
export ASAN_OPTIONS="${ASAN_OPTIONS:-}quarantine_size_mb=4:thread_local_quarantine_size_kb=64"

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
    sleep 0.1
}
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (expected=[$2] actual=[$3])"; FAIL=1; fi; }

start_daemon || { echo "FAIL daemon"; exit 1; }
for prof in vinput-keyboard-v1 vinput-mouse-rel-v1 vinput-mouse-abs-v1; do
    vinputctl persist create "$prof" >/dev/null 2>&1 || { echo "FAIL create $prof"; FAIL=1; }
done

# --- 1 & 2 & 4 & 5: uinput producer, consumer FD survives restart, release on crash ---
# Consumer opens the fixed path first (no producer yet) and reads 8 events.
VINPUT_ROLE=consumer timeout 20 "$BUILD/evread" /dev/input/vinput-keyboard 8 >"$WORK/kb.out" 2>"$WORK/kb.err" &
C1=$!
for _ in $(seq 1 100); do grep -q 'name=Virtual Keyboard' "$WORK/kb.out" 2>/dev/null && break; sleep 0.05; done
# Producer #1: press KEY_A then crash (no UI_DEV_DESTROY).
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" keyboard crash:30:400 >"$WORK/p1.log" 2>&1
# Producer #2 (restart): press KEY_B then normal destroy.
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" keyboard press:48:200 >"$WORK/p2.log" 2>&1
wait "$C1"; krc=$?
C1=""
check "uinput keyboard consumer exit" 0 $krc
grep -qx 'event type=1 code=30 value=1' "$WORK/kb.out" && echo "PASS uinput KEY_A press" || { echo "FAIL uinput KEY_A press"; cat "$WORK/kb.out" >&2; FAIL=1; }
grep -qx 'event type=1 code=30 value=0' "$WORK/kb.out" && echo "PASS release KEY_A on crash" || { echo "FAIL release KEY_A on crash"; FAIL=1; }
grep -qx 'event type=1 code=48 value=1' "$WORK/kb.out" && echo "PASS uinput KEY_B after restart (same FD)" || { echo "FAIL uinput KEY_B after restart"; FAIL=1; }
grep -qx 'event type=0 code=0 value=0' "$WORK/kb.out" && echo "PASS SYN_REPORT delivered" || { echo "FAIL SYN_REPORT"; FAIL=1; }

# --- 6: relative + absolute mouse delivery and capability match ---
VINPUT_ROLE=consumer timeout 15 "$BUILD/evread" /dev/input/vinput-mouse-rel 6 >"$WORK/mr.out" 2>"$WORK/mr.err" &
C1=$!
for _ in $(seq 1 100); do grep -q 'name=Virtual Relative Mouse' "$WORK/mr.out" 2>/dev/null && break; sleep 0.05; done
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" mouse-rel press:0:200 >"$WORK/mrp.log" 2>&1
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" mouse-rel press:272:150 >"$WORK/mrp2.log" 2>&1
wait "$C1"; mrc=$?
C1=""
check "rel mouse consumer exit" 0 $mrc
grep -qx 'event type=2 code=0 value=25' "$WORK/mr.out" && echo "PASS rel mouse EV_REL REL_X" || { echo "FAIL rel mouse EV_REL"; cat "$WORK/mr.out" >&2; FAIL=1; }
grep -qx 'event type=1 code=272 value=1' "$WORK/mr.out" && echo "PASS rel mouse BTN_LEFT" || { echo "FAIL rel mouse BTN_LEFT"; FAIL=1; }
grep -qx 'event type=1 code=272 value=0' "$WORK/mr.out" && echo "PASS rel mouse button release" || { echo "FAIL rel mouse button release"; FAIL=1; }

VINPUT_ROLE=consumer timeout 15 "$BUILD/evread" /dev/input/vinput-mouse-abs 6 >"$WORK/ma.out" 2>"$WORK/ma.err" &
C1=$!
for _ in $(seq 1 100); do grep -q 'name=Virtual Absolute Mouse' "$WORK/ma.out" 2>/dev/null && break; sleep 0.05; done
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" mouse-abs press:0:200 >"$WORK/map.log" 2>&1
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" mouse-abs press:272:150 >"$WORK/map2.log" 2>&1
wait "$C1"; marc=$?
C1=""
check "abs mouse consumer exit" 0 $marc
grep -qx 'event type=3 code=0 value=960' "$WORK/ma.out" && echo "PASS abs mouse EV_ABS ABS_X" || { echo "FAIL abs mouse EV_ABS"; cat "$WORK/ma.out" >&2; FAIL=1; }
grep -qx 'event type=1 code=272 value=1' "$WORK/ma.out" && echo "PASS abs mouse BTN_LEFT" || { echo "FAIL abs mouse BTN_LEFT"; FAIL=1; }

# --- gamepad with VINPUT_PERSIST=1 stays dynamic (no abs-mouse misclassification) ---
persist_before=$(vinputctl persist list --json 2>/dev/null | jq '.devices | length')
dyn_before=$(vinputctl list --json 2>/dev/null | jq '.devices | length')
rm -f "$WORK/gptrig"
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" gamepad "waitwrite:304:$WORK/gptrig" >"$WORK/gp.log" 2>&1 &
GP=$!
for _ in $(seq 1 100); do grep -q '^created' "$WORK/gp.log" 2>/dev/null && break; sleep 0.05; done
dyn_created=$(vinputctl list --json 2>/dev/null | jq '.devices | length')
VINPUT_ROLE=consumer timeout 10 "$BUILD/evread" /dev/input/event1000 2 >"$WORK/gp.out" 2>"$WORK/gp.err" &
C1=$!
for _ in $(seq 1 100); do grep -q 'name=' "$WORK/gp.out" 2>/dev/null && break; sleep 0.05; done
touch "$WORK/gptrig"
wait "$C1"; gpc=$?
C1=""
wait "$GP" 2>/dev/null; gprc=$?
sleep 0.2
persist_after=$(vinputctl persist list --json 2>/dev/null | jq '.devices | length')
dyn_after=$(vinputctl list --json 2>/dev/null | jq '.devices | length')
check "gamepad producer exit" 0 $gprc
check "gamepad consumer exit" 0 $gpc
check "gamepad not attached (persist unchanged)" "$persist_before" "$persist_after"
check "gamepad created dynamic" "$((dyn_before + 1))" "$dyn_created"
grep -qx 'event type=1 code=304 value=1' "$WORK/gp.out" && echo "PASS gamepad BTN_SOUTH dynamic delivery" || { echo "FAIL gamepad BTN_SOUTH"; cat "$WORK/gp.out" >&2; FAIL=1; }
# FF still works on the dynamic gamepad path with VINPUT_PERSIST=1
# (no node arg: uinput_ff_test auto-detects the dynamic node from the registry)
VINPUT_ROLE=both VINPUT_PERSIST=1 "$BUILD/uinput_ff_test" >"$WORK/ff.out" 2>"$WORK/ff.err"
ffrc=$?
check "gamepad FF dynamic (uinput_ff_test)" 0 $ffrc
grep -qx 'uinput ff ok' "$WORK/ff.out" && echo "PASS gamepad FF handshake" || { echo "FAIL gamepad FF"; cat "$WORK/ff.out" "$WORK/ff.err" >&2; FAIL=1; }
# dynamic gamepad removed after producer exit
dyn_now=$(vinputctl list --json 2>/dev/null | jq '.devices | length')
check "gamepad dynamic cleaned up" "$dyn_before" "$dyn_now"

# --- full-range keyboard (KEY_RANGES 1..766, as real Sunshine/libvirtualhid
#     advertises) must attach to the persistent keyboard, not go dynamic. ---
dyn_kbf_before=$(vinputctl list --json 2>/dev/null | jq '.devices | length')
VINPUT_ROLE=consumer timeout 10 "$BUILD/evread" /dev/input/vinput-keyboard 1 >"$WORK/kbf.out" 2>"$WORK/kbf.err" &
C1=$!
for _ in $(seq 1 100); do grep -q 'name=Virtual Keyboard' "$WORK/kbf.out" 2>/dev/null && break; sleep 0.05; done
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" keyboard-full press:30:2000 >"$WORK/kbf.log" 2>&1 &
KP=$!
for _ in $(seq 1 100); do grep -q '^created' "$WORK/kbf.log" 2>/dev/null && break; sleep 0.05; done
# The producer's UI_DEV_CREATE must succeed (attach) with no dynamic fallback;
# the KEY_A delivery to the persistent path below proves the lease was granted
# (submit without a lease is rejected with EACCES).
grep -q '^created' "$WORK/kbf.log" 2>/dev/null && echo "PASS full-range keyboard UI_DEV_CREATE (attach)" || { echo "FAIL full-range keyboard UI_DEV_CREATE"; cat "$WORK/kbf.log" >&2; FAIL=1; }
dyn_kbf_created=$(vinputctl list --json 2>/dev/null | jq '.devices | length')
check "full-range keyboard no dynamic fallback" "$dyn_kbf_before" "$dyn_kbf_created"
wait "$C1"; kbf_rc=$?
C1=""
check "full-range keyboard consumer exit" 0 $kbf_rc
grep -qx 'event type=1 code=30 value=1' "$WORK/kbf.out" && echo "PASS full-range keyboard KEY_A delivery" || { echo "FAIL full-range keyboard KEY_A"; cat "$WORK/kbf.out" >&2; FAIL=1; }
wait "$KP" 2>/dev/null || true

# --- mouse button held then SIGKILL -> release event delivered ---
VINPUT_ROLE=consumer timeout 10 "$BUILD/evread" /dev/input/vinput-mouse-rel 4 >"$WORK/mk.out" 2>"$WORK/mk.err" &
C1=$!
for _ in $(seq 1 100); do grep -q 'name=Virtual Relative Mouse' "$WORK/mk.out" 2>/dev/null && break; sleep 0.05; done
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" mouse-rel press:272:5000 >"$WORK/mk.log" 2>&1 &
MP=$!
for _ in $(seq 1 100); do grep -q '^created' "$WORK/mk.log" 2>/dev/null && break; sleep 0.05; done
kill -9 "$MP" 2>/dev/null
wait "$MP" 2>/dev/null || true
wait "$C1"; mkc=$?
C1=""
check "mouse SIGKILL consumer exit" 0 $mkc
grep -qx 'event type=1 code=272 value=1' "$WORK/mk.out" && echo "PASS mouse BTN_LEFT press" || { echo "FAIL mouse BTN_LEFT press"; FAIL=1; }
grep -qx 'event type=1 code=272 value=0' "$WORK/mk.out" && echo "PASS mouse BTN_LEFT release on SIGKILL" || { echo "FAIL mouse release on SIGKILL"; cat "$WORK/mk.out" >&2; FAIL=1; }
grep -qx 'event type=0 code=0 value=0' "$WORK/mk.out" && echo "PASS mouse SYN after SIGKILL" || { echo "FAIL mouse SYN after SIGKILL"; FAIL=1; }

# --- UI_DEV_DESTROY then re-create on the same FD resets persistent state ---
VINPUT_ROLE=consumer timeout 10 "$BUILD/evread" /dev/input/vinput-mouse-rel 2 >"$WORK/rec.out" 2>"$WORK/rec.err" &
C1=$!
for _ in $(seq 1 100); do grep -q 'name=Virtual Relative Mouse' "$WORK/rec.out" 2>/dev/null && break; sleep 0.05; done
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" keyboard recreate >"$WORK/rec.log" 2>&1
recrc=$?
wait "$C1"; recc=$?
C1=""
check "recreate producer exit" 0 $recrc
check "recreate consumer exit" 0 $recc
grep -qx 'event type=2 code=0 value=25' "$WORK/rec.out" && echo "PASS recreate mouse-rel after keyboard (state reset)" || { echo "FAIL recreate state reset"; cat "$WORK/rec.out" "$WORK/rec.err" >&2; FAIL=1; }

# --- attach failure is NOT hidden by a dynamic fallback ---
before=$(vinputctl list --json 2>/dev/null | jq '.devices | length')
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" badcap create >"$WORK/badcap.log" 2>&1
badrc=$?
after=$(vinputctl list --json 2>/dev/null | jq '.devices | length')
check "badcap UI_DEV_CREATE fails" 1 $badrc
check "badcap no dynamic fallback" "$before" "$after"

# --- double attach via uinput: second producer rejected while first holds ---
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" keyboard press:30:2000 >"$WORK/hold.log" 2>&1 &
HP=$!
for _ in $(seq 1 100); do grep -q '^created' "$WORK/hold.log" 2>/dev/null && break; sleep 0.05; done
VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" keyboard create >"$WORK/dbl.log" 2>&1
drc=$?
check "double attach via uinput rejected" 1 $drc
wait "$HP" 2>/dev/null || true

# --- 7: 100+ reconnect cycles, no FD/memory growth ---
base_fds=$(ls "/proc/$SERVER_PID/fd" 2>/dev/null | wc -l)
base_rss=$(awk '/VmRSS/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)
for i in $(seq 1 120); do
    VINPUT_ROLE=producer VINPUT_PERSIST=1 "$BUILD/uinput_persist_producer" keyboard press:30:20 >/dev/null 2>&1 || { echo "FAIL reconnect cycle $i"; FAIL=1; break; }
done
sleep 0.3
end_fds=$(ls "/proc/$SERVER_PID/fd" 2>/dev/null | wc -l)
end_rss=$(awk '/VmRSS/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)
echo "reconnect 120x: base(fds=$base_fds rss=${base_rss}KB) end(fds=$end_fds rss=${end_rss}KB)"
[ "$end_fds" -le "$((base_fds + 4))" ] && echo "PASS reconnect FD stability" || { echo "FAIL reconnect FD stability"; FAIL=1; }
[ "$end_rss" -le "$((base_rss + 8192))" ] && echo "PASS reconnect RSS stability" || { echo "FAIL reconnect RSS stability"; FAIL=1; }

stop_daemon

[ "$FAIL" -ne 0 ] && { echo "logs: $WORK"; exit 1; }
rm -rf "$WORK"
exit 0