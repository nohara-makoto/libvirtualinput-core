#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P5 stage-3 acceptance test: standalone Xorg + xf86-input-evdev integration.
#
# Verifies, without Sunshine and without a real /dev/uinput or physical input:
#   1. vinputd owns 3 persistent logical devices (keyboard / rel mouse / abs mouse).
#   2. An unmodified Xorg (LD_PRELOAD consumer) opens the 3 fixed paths and
#      enumerates them as XInput devices (xinput list).
#   3. A standard-uinput-API producer (VINPUT_PERSIST=1) drives the keyboard,
#      relative mouse and absolute mouse; events reach Xorg (xinput test-xi2).
#   4. After the producer stops, a new producer re-attaches and input resumes on
#      the SAME Xorg process (no Xorg restart, same consumer FD).
#   5. xorg.conf is static (no dynamic rewrite).
#
# Requires: Xorg, xinput, xdpyinfo, xserver-xorg-input-evdev, xserver-xorg-video-dummy.
# Uses an independent socket / display / work dir; never touches other environments.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-p5xorg.XXXXXX")"
SERVER_PID=""
XORG_PID=""
DISP=""
FAIL=0

cleanup() {
    [ -n "$XORG_PID" ] && kill "$XORG_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
    if [ -n "$DISP" ]; then
        rm -f "/tmp/.X${DISP}-lock" "/tmp/.X11-unix/X${DISP}" 2>/dev/null || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

export PATH="$ROOT/target/debug:$PATH"
export VINPUT_SOCKET="$WORK/run/control.sock"

check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (expected=[$2] actual=[$3])"; FAIL=1; fi; }
has() { if grep -q "$2" "$1" 2>/dev/null; then echo "PASS $3"; else echo "FAIL $3"; FAIL=1; fi; }
hasnt() { if grep -q "$2" "$1" 2>/dev/null; then echo "FAIL $3"; FAIL=1; else echo "PASS $3"; fi; }

# --- pick a free display :N ---
for n in $(seq 99 140); do
    if [ ! -e "/tmp/.X${n}-lock" ] && [ ! -e "/tmp/.X11-unix/X${n}" ]; then DISP=$n; break; fi
done
[ -n "$DISP" ] || { echo "FAIL no free display"; exit 1; }
export DISPLAY=":${DISP}"

# --- start daemon + persistent devices ---
mkdir -p -m 700 "$WORK/run"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
[ -S "$VINPUT_SOCKET" ] || { echo "FAIL daemon"; exit 1; }

for prof in vinput-keyboard-v1 vinput-mouse-rel-v1 vinput-mouse-abs-v1; do
    vinputctl persist create "$prof" >/dev/null 2>&1 || { echo "FAIL create $prof"; FAIL=1; }
done
npersist=$(vinputctl persist list --json 2>/dev/null | jq '.devices | length')
check "3 persistent devices created" 3 "$npersist"

# --- static xorg.conf (no dynamic rewrite) ---
cat >"$WORK/xorg.conf" <<'EOF'
Section "ServerFlags"
    Option "AutoAddDevices" "false"
    Option "DontVTSwitch" "true"
    Option "PciForceNone" "true"
    Option "BlankTime" "0"
    Option "StandbyTime" "0"
    Option "SuspendTime" "0"
    Option "OffTime" "0"
EndSection
Section "InputDevice"
    Identifier "vinput-keyboard"
    Driver "evdev"
    Option "Device" "/dev/input/vinput-keyboard"
    Option "CoreKeyboard" "true"
EndSection
Section "InputDevice"
    Identifier "vinput-mouse-rel"
    Driver "evdev"
    Option "Device" "/dev/input/vinput-mouse-rel"
    Option "CorePointer" "true"
EndSection
Section "InputDevice"
    Identifier "vinput-mouse-abs"
    Driver "evdev"
    Option "Device" "/dev/input/vinput-mouse-abs"
EndSection
Section "Device"
    Identifier "dummy"
    Driver "dummy"
    VideoRam 256000
EndSection
Section "Monitor"
    Identifier "monitor"
    HorizSync 28.0-80.0
    VertRefresh 43.0-75.0
EndSection
Section "Screen"
    Identifier "screen"
    Device "dummy"
    Monitor "monitor"
    DefaultDepth 24
    SubSection "Display"
        Depth 24
        Modes "1024x768"
    EndSubSection
EndSection
Section "ServerLayout"
    Identifier "layout"
    Screen "screen"
    InputDevice "vinput-keyboard"
    InputDevice "vinput-mouse-rel"
    InputDevice "vinput-mouse-abs"
EndSection
EOF
mkdir -p "$WORK/emptyconf"
sum_before=$(sha256sum "$WORK/xorg.conf" | awk '{print $1}')

# --- start Xorg (unmodified) with the preload as a consumer ---
env LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny VINPUT_SOCKET="$VINPUT_SOCKET" \
    "${XORG_BIN:-/usr/lib/xorg/Xorg}" ":$DISP" \
    -config "$WORK/xorg.conf" -configdir "$WORK/emptyconf" \
    -logfile "$WORK/xorg.log" -novtswitch -nolisten tcp >"$WORK/xorg.stdout" 2>&1 &
XORG_PID=$!
ready=0
for _ in $(seq 1 200); do xdpyinfo >/dev/null 2>&1 && { ready=1; break; }; sleep 0.1; done
check "Xorg started" 1 "$ready"
[ "$ready" = 1 ] || { echo "--- xorg.stdout ---"; cat "$WORK/xorg.stdout" >&2; echo "--- xorg.log ---"; tail -40 "$WORK/xorg.log" >&2; exit 1; }

# --- 2: Xorg enumerates the 3 fixed paths as XInput devices ---
xinput list >"$WORK/xinput0.log" 2>&1
has "$WORK/xinput0.log" 'vinput-keyboard' "Xorg sees vinput-keyboard"
has "$WORK/xinput0.log" 'vinput-mouse-rel' "Xorg sees vinput-mouse-rel"
has "$WORK/xinput0.log" 'vinput-mouse-abs' "Xorg sees vinput-mouse-abs"

PROD="$BUILD/uinput_persist_producer"
runprod() { env LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    VINPUT_PERSIST=1 VINPUT_REAL_INPUT=deny VINPUT_SOCKET="$VINPUT_SOCKET" "$PROD" "$@"; }

# --- 3a: keyboard press/release reaches Xorg (keycode 38 = KEY_A) ---
timeout 6 xinput test-xi2 --root >"$WORK/kb.log" 2>&1 &
XP=$!; sleep 1
runprod keyboard press:30:600 >/dev/null 2>&1
wait $XP 2>/dev/null
has "$WORK/kb.log" 'detail: 38' "keyboard KEY_A reaches Xorg"

# --- 3b: relative mouse motion + button ---
timeout 6 xinput test-xi2 --root >"$WORK/rel.log" 2>&1 &
XP=$!; sleep 1
runprod mouse-rel press:0:500 >/dev/null 2>&1
runprod mouse-rel press:272:500 >/dev/null 2>&1
wait $XP 2>/dev/null
has "$WORK/rel.log" 'EVENT type 6 (Motion)' "relative mouse motion reaches Xorg"
has "$WORK/rel.log" 'EVENT type 4 (ButtonPress)' "relative mouse button reaches Xorg"

# --- 3c: absolute mouse motion (root coords) + button ---
timeout 6 xinput test-xi2 --root >"$WORK/abs.log" 2>&1 &
XP=$!; sleep 1
runprod mouse-abs press:0:500 >/dev/null 2>&1
runprod mouse-abs press:272:500 >/dev/null 2>&1
wait $XP 2>/dev/null
has "$WORK/abs.log" 'root: 15.00/384.00' "absolute mouse ABS_X=960 maps to root x=15"
has "$WORK/abs.log" 'EVENT type 4 (ButtonPress)' "absolute mouse button reaches Xorg"

# --- 4: producer restart, same Xorg process, input resumes ---
xpid_before=$(pgrep -f "Xorg :$DISP" | head -1)
timeout 8 xinput test-xi2 --root >"$WORK/re.log" 2>&1 &
XP=$!; sleep 1
runprod keyboard press:30:400 >/dev/null 2>&1   # KEY_A
sleep 1
runprod keyboard press:48:400 >/dev/null 2>&1   # KEY_B (new producer, same Xorg)
wait $XP 2>/dev/null
xpid_after=$(pgrep -f "Xorg :$DISP" | head -1)
check "Xorg process unchanged across producer restart" "$xpid_before" "$xpid_after"
has "$WORK/re.log" 'detail: 38' "KEY_A before restart reaches Xorg"
has "$WORK/re.log" 'detail: 56' "KEY_B after restart reaches same Xorg"

# --- 5: xorg.conf was not rewritten (checksum unchanged) ---
sum_after=$(sha256sum "$WORK/xorg.conf" | awk '{print $1}')
check "xorg.conf static (checksum unchanged)" "$sum_before" "$sum_after"

[ "$FAIL" -ne 0 ] && { echo "logs: $WORK"; exit 1; }
rm -rf "$WORK"
exit 0