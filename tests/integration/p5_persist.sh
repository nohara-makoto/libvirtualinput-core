#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P5 stage-1 acceptance test: persistent logical devices & fixed paths.
#
# Covers:
#   1. open fixed path with no producer
#   2. capability query with no producer
#   3. coexistence of persistent and dynamic devices
#   4. producer association + ownership (lease) verification
#   5. rejection of inappropriate producer attach (kind/double/capability)
#   6. logical device survives producer disconnect
#
# Uses an independent socket / work dir; never touches existing environments.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-p5persist.XXXXXX")"
SERVER_PID=""
P1=""
FAIL=0

cleanup() {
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

check() { # name expected actual
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (expected=[$2] actual=[$3])"; FAIL=1; fi
}

start_daemon || { echo "FAIL daemon"; exit 1; }

# --- setup: create the three persistent devices (admin) ---
for prof in vinput-keyboard-v1 vinput-mouse-rel-v1 vinput-mouse-abs-v1; do
    vinputctl persist create "$prof" >/dev/null 2>"$WORK/create_$prof.err" || { echo "FAIL persist create $prof"; cat "$WORK/create_$prof.err" >&2; FAIL=1; }
done

# --- 1 & 2: open + capability with NO producer attached ---
VINPUT_ROLE=consumer "$BUILD/persist_probe" /dev/input/vinput-keyboard >"$WORK/kb.out" 2>"$WORK/kb.err"
check "keyboard open (no producer)" 0 $?
grep -q '^name=Virtual Keyboard ' "$WORK/kb.out" && echo "PASS keyboard name" || { echo "FAIL keyboard name"; cat "$WORK/kb.out" "$WORK/kb.err" >&2; FAIL=1; }
grep -q '^ev=0,1' "$WORK/kb.out" && echo "PASS keyboard EV_KEY" || { echo "FAIL keyboard EV_KEY"; FAIL=1; }
grep -q '^keys=.*30' "$WORK/kb.out" && echo "PASS keyboard KEY_A capability" || { echo "FAIL keyboard KEY_A capability"; FAIL=1; }

VINPUT_ROLE=consumer "$BUILD/persist_probe" /dev/input/vinput-mouse-rel >"$WORK/mr.out" 2>"$WORK/mr.err"
check "rel mouse open (no producer)" 0 $?
grep -q '^name=Virtual Relative Mouse ' "$WORK/mr.out" && echo "PASS rel mouse name" || { echo "FAIL rel mouse name"; FAIL=1; }
grep -q '^rel=0,1,' "$WORK/mr.out" && echo "PASS rel mouse EV_REL" || { echo "FAIL rel mouse EV_REL"; cat "$WORK/mr.out" >&2; FAIL=1; }

VINPUT_ROLE=consumer "$BUILD/persist_probe" /dev/input/vinput-mouse-abs >"$WORK/ma.out" 2>"$WORK/ma.err"
check "abs mouse open (no producer)" 0 $?
grep -q '^name=Virtual Absolute Mouse ' "$WORK/ma.out" && echo "PASS abs mouse name" || { echo "FAIL abs mouse name"; FAIL=1; }
grep -q '^abs=0,1' "$WORK/ma.out" && echo "PASS abs mouse EV_ABS" || { echo "FAIL abs mouse EV_ABS"; FAIL=1; }
# relative and absolute mice are distinct devices/paths
grep -q '^rel=' "$WORK/mr.out" && ! grep -q '^rel=0,1' "$WORK/ma.out" && echo "PASS rel/abs distinct" || { echo "FAIL rel/abs distinct"; FAIL=1; }

# --- devnum consistency: fixed-path stat/fstat == broker descriptor ---
vinputctl persist list --json >"$WORK/plist0.json" 2>/dev/null
kb_minor=$(jq -r '.devices[] | select(.name=="Virtual Keyboard") | .event_devnum.minor' "$WORK/plist0.json")
mr_minor=$(jq -r '.devices[] | select(.name=="Virtual Relative Mouse") | .event_devnum.minor' "$WORK/plist0.json")
ma_minor=$(jq -r '.devices[] | select(.name=="Virtual Absolute Mouse") | .event_devnum.minor' "$WORK/plist0.json")
kb_rdev=$(grep '^rdev=' "$WORK/kb.out" | cut -d= -f2 | cut -d: -f2)
mr_rdev=$(grep '^rdev=' "$WORK/mr.out" | cut -d= -f2 | cut -d: -f2)
ma_rdev=$(grep '^rdev=' "$WORK/ma.out" | cut -d= -f2 | cut -d: -f2)
check "keyboard devnum == descriptor" "$kb_minor" "$kb_rdev"
check "rel mouse devnum == descriptor" "$mr_minor" "$mr_rdev"
check "abs mouse devnum == descriptor" "$ma_minor" "$ma_rdev"
# persistent minors are distinct from each other and from the dynamic range
[ "$kb_minor" != "$mr_minor" ] && [ "$mr_minor" != "$ma_minor" ] && [ "$kb_minor" -ge 200000 ] && echo "PASS persistent devnum distinct/high" || { echo "FAIL persistent devnum distinct/high"; FAIL=1; }

# --- 3: coexistence of persistent (keyboard) and dynamic (gamepad) ---
"$BUILD/producer" 100 >"$WORK/dyn.log" 2>&1 &
P1=$!
for _ in $(seq 1 100); do grep -q '^ready ' "$WORK/dyn.log" 2>/dev/null && break; sleep 0.05; done
# dynamic gamepad on event1000 delivers BTN_SOUTH
VINPUT_ROLE=consumer timeout 8 "$BUILD/evread" /dev/input/event1000 4 >"$WORK/dyn_ev.out" 2>"$WORK/dyn_ev.err"
drc=$?
# dynamic devnum is in the low range and distinct from persistent (probe while alive)
VINPUT_ROLE=consumer "$BUILD/persist_probe" /dev/input/event1000 >"$WORK/dyn_probe.out" 2>"$WORK/dyn_probe.err"
dyn_minor=$(grep '^rdev=' "$WORK/dyn_probe.out" | cut -d= -f2 | cut -d: -f2)
# persistent keyboard delivers KEY_A while the dynamic device coexists.
# The consumer must open first, then the producer submits.
VINPUT_ROLE=consumer timeout 8 "$BUILD/evread" /dev/input/vinput-keyboard 1 >"$WORK/kb_ev.out" 2>"$WORK/kb_ev.err" &
KP=$!
for _ in $(seq 1 100); do grep -q 'name=Virtual Keyboard' "$WORK/kb_ev.out" 2>/dev/null && break; sleep 0.05; done
VINPUT_ROLE=producer "$BUILD/persist_producer" vinput-keyboard-v1 submit:1:30:1 >"$WORK/kbp.log" 2>&1
wait "$KP"; krc=$?
wait "$P1" 2>/dev/null || true; P1=""
check "dynamic gamepad coexist" 0 $drc
grep -qx 'event type=1 code=304 value=1' "$WORK/dyn_ev.out" && echo "PASS dynamic gamepad event" || { echo "FAIL dynamic gamepad event"; cat "$WORK/dyn_ev.out" >&2; FAIL=1; }
check "persistent keyboard coexist" 0 $krc
grep -qx 'event type=1 code=30 value=1' "$WORK/kb_ev.out" && echo "PASS persistent keyboard event" || { echo "FAIL persistent keyboard event"; cat "$WORK/kb_ev.out" "$WORK/kb_ev.err" >&2; FAIL=1; }
[ -n "$dyn_minor" ] && [ "$dyn_minor" -lt 200000 ] && [ "$dyn_minor" != "$kb_minor" ] && echo "PASS dynamic devnum low/distinct" || { echo "FAIL dynamic devnum low/distinct (minor=$dyn_minor)"; FAIL=1; }

# --- 4: association + ownership (lease) ---
# submit without attach must be rejected with EACCES (13)
"$BUILD/persist_producer" vinput-keyboard-v1 rawsubmit:1:1:30:1 >"$WORK/rawsub.out" 2>&1
check "submit without lease rejected" "submiterr:13" "$(cat "$WORK/rawsub.out")"
# canonical attach succeeds
"$BUILD/persist_producer" vinput-keyboard-v1 attach >"$WORK/att.out" 2>&1
check "canonical attach" 0 $?
grep -q '^attached:' "$WORK/att.out" && echo "PASS attach returns device" || { echo "FAIL attach returns device"; cat "$WORK/att.out" >&2; FAIL=1; }

# --- 5: rejection of inappropriate producer ---
# kind mismatch (declare mouse kind 3 for the keyboard) -> ENOTSUP (95)
"$BUILD/persist_producer" vinput-keyboard-v1 bad:3 >"$WORK/bad.out" 2>&1
check "kind mismatch rejected" "rejected:95" "$(cat "$WORK/bad.out")"
# double attach: first producer holds, second attach -> EBUSY (16)
"$BUILD/persist_producer" vinput-keyboard-v1 hold:2500 >"$WORK/hold.out" 2>&1 &
HP=$!
for _ in $(seq 1 100); do grep -q '^attached:' "$WORK/hold.out" 2>/dev/null && break; sleep 0.05; done
"$BUILD/persist_producer" vinput-keyboard-v1 attach >"$WORK/att2.out" 2>&1
check "double attach rejected" "attacherr:16" "$(cat "$WORK/att2.out")"
wait "$HP" 2>/dev/null || true

# --- 6: device survives producer disconnect ---
# hold attaches then disconnects without detach; the device must persist.
"$BUILD/persist_producer" vinput-keyboard-v1 hold:300 >"$WORK/hold2.out" 2>&1
grep -q '^attached:' "$WORK/hold2.out" || { echo "FAIL hold attach"; FAIL=1; }
vinputctl persist list --json >"$WORK/plist.json" 2>/dev/null
if jq -e '.devices | length == 3' "$WORK/plist.json" >/dev/null 2>&1; then
    echo "PASS persistent devices survive disconnect"
else
    echo "FAIL persistent devices survive disconnect"; cat "$WORK/plist.json" >&2; FAIL=1
fi
# consumer can still open + query capability after the producer is gone
VINPUT_ROLE=consumer "$BUILD/persist_probe" /dev/input/vinput-keyboard >"$WORK/kb2.out" 2>"$WORK/kb2.err"
check "reopen after disconnect" 0 $?
grep -q '^name=Virtual Keyboard ' "$WORK/kb2.out" && echo "PASS capability intact after disconnect" || { echo "FAIL capability intact"; FAIL=1; }
# and a new producer can attach again
"$BUILD/persist_producer" vinput-keyboard-v1 attach >"$WORK/att3.out" 2>&1
check "reattach after disconnect" 0 $?

# --- 7: creation order does not change fixed-path devnum ---
stop_daemon
start_daemon || { echo "FAIL daemon (order)"; exit 1; }
vinputctl persist create vinput-mouse-abs-v1 >/dev/null 2>&1
vinputctl persist create vinput-mouse-rel-v1 >/dev/null 2>&1
vinputctl persist create vinput-keyboard-v1 >/dev/null 2>&1
VINPUT_ROLE=consumer "$BUILD/persist_probe" /dev/input/vinput-keyboard >"$WORK/kb_ord.out" 2>"$WORK/kb_ord.err"
kb_ord_minor=$(grep '^rdev=' "$WORK/kb_ord.out" | cut -d= -f2 | cut -d: -f2)
check "keyboard devnum order-independent" "$kb_minor" "$kb_ord_minor"
stop_daemon

[ "$FAIL" -ne 0 ] && { echo "logs: $WORK"; exit 1; }
rm -rf "$WORK"
exit 0