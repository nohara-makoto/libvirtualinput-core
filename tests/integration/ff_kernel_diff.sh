#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P11 kernel differential test: SAME FF program against
#   (A) the REAL Linux kernel (hid-nintendo, CONFIG_NINTENDO_FF) via /dev/uhid
#   (B) libvirtualinput (vinputd) via libvinput-preload.so
# and compares the raw 0x10 UHID rumble reports (amplitude, left/right
# independence, event sequence, timing, stop state).  The real kernel is the
# INDEPENDENT reference; this is NOT a self-referential test.
#
# Two independent cases are run for each path:
#   natural : length=200 ms effect with NO explicit stop -> verifies the effect
#             expires naturally after length.
#   explicit: length=5000 ms effect with an explicit EV_FF stop after 300 ms ->
#             verifies the effect stops when requested.
# Both low-only (left) and high-only (right) actuators are exercised.
#
# Requires: /dev/uhid accessible (ACL/user in input group), CONFIG_NINTENDO_FF.
# No host intervention / privilege change is performed.  If /dev/uhid is not
# accessible, prints SKIP with the exact preparation the human must do.
# Existing physical controllers are never touched: the UHID device is selected
# by snapshotting event nodes before creation and picking only the newly-bound
# node.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-ffkdiff.XXXXXX")"
SERVER_PID=""; CAP_PID=""
rc=0
cleanup() {
    [ -n "$CAP_PID" ] && kill "$CAP_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
    if [ "$rc" -ne 0 ]; then
        echo "FAIL logs preserved in: $WORK"
    else
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; rc=1; exit 1; }

if [ ! -x "$BUILD/ff_kernel_capture" ] || [ ! -x "$BUILD/ff_consumer" ]; then
    echo "SKIP ff_kernel_diff: build ff_kernel_capture and ff_consumer first"; exit 77
fi

# Verify no system-wide preload could affect the real-kernel path.
# Host configuration is not changed; we only observe and skip if preload exists.
if [ -e /etc/ld.so.preload ] && [ -s /etc/ld.so.preload ]; then
    echo "SKIP ff_kernel_diff: /etc/ld.so.preload is non-empty (system-wide preload active)"
    echo "  Real-kernel path requires no interposer.  Remove preload or empty the file."
    exit 77
fi

MAX_RETRIES=5
CAP_SECS=6

export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"

# --- create a fresh uhid device and find its event node (real-kernel path only) ---
create_node() {
    local tag="$1"
    local outcap="$WORK/real-cap-$tag.cap"
    local outerrc="$WORK/real-cap-$tag.err"

    env -u LD_PRELOAD -u VINPUT_MODE -u VINPUT_ROLE \
        VINPUT_REAL_INPUT=deny \
        "$BUILD/ff_kernel_capture" "$CAP_SECS" >"$outcap" 2>"$outerrc" &
    CAP_PID=$!
    for _ in $(seq 1 200); do grep -q '^READY' "$outcap" 2>/dev/null && break; sleep 0.05; done
    if ! grep -q '^READY' "$outcap" 2>/dev/null; then
        kill "$CAP_PID" 2>/dev/null || true
        wait "$CAP_PID" 2>/dev/null || true
        CAP_PID=""
        if grep -qi 'open uhid' "$outerrc" 2>/dev/null; then
            echo "SKIP ff_kernel_diff: /dev/uhid not accessible"
            echo "  HUMAN PREP: grant the test user access to /dev/uhid, e.g.:"
            echo "    sudo usermod -aG input \$USER   (or a udev ACL for /dev/uhid)"
            echo "  and ensure CONFIG_NINTENDO_FF=y (kernel built-in) and CONFIG_UHID=m."
            exit 77
        fi
        fail "real kernel ($tag): capture did not signal READY"; cat "$outerrc" >&2
    fi

    # Read the UNIQ identifier that the capture assigned to the UHID device.
    local uniq; uniq=$(grep '^UNIQ ' "$outcap" | head -1 | sed 's/^UNIQ //')
    if [ -z "$uniq" ]; then
        kill "$CAP_PID" 2>/dev/null || true
        wait "$CAP_PID" 2>/dev/null || true
        CAP_PID=""
        fail "real kernel ($tag): capture did not report UNIQ"
    fi

    # Match the created device by HID_UNIQ in the parent HID device's uevent,
    # not by input device name/event-number/creation-time.  Linux sets
    # input->uniq to the controller MAC address, so input device uniq does NOT
    # match UHID_CREATE2.uniq.  The HID_UNIQ in the parent HID device's uevent
    # does match.
    local node=""; local matches=0
    for _ in $(seq 1 400); do
        matches=0; node=""
        for h in /sys/bus/hid/devices/*; do
            [ -e "$h/uevent" ] || continue
            local hid_uniq; hid_uniq=$(grep '^HID_UNIQ=' "$h/uevent" 2>/dev/null | cut -d= -f2-)
            [ "$hid_uniq" = "$uniq" ] || continue
            # Found the HID device.  Get its event node(s).  Filter by exact
            # input device name "Nintendo Switch Pro Controller" to exclude
            # the IMU sub-device ("Nintendo Switch Pro Controller (IMU)").
            for e in "$h"/input/input*/event*; do
                [ -e "$e" ] || continue
                local iname; iname=$(cat "${e%/*}/name" 2>/dev/null)
                [ "$iname" = "Nintendo Switch Pro Controller" ] || continue
                node="/dev/input/${e##*/}"
                matches=$((matches + 1))
            done
        done
        if [ "$matches" -ge 1 ]; then break; fi
        sleep 0.05
    done
    if [ "$matches" -ne 1 ]; then
        kill "$CAP_PID" 2>/dev/null || true
        wait "$CAP_PID" 2>/dev/null || true
        CAP_PID=""
        fail "real kernel ($tag): expected exactly 1 event node for HID_UNIQ=$uniq, found $matches"
    fi
    echo "$node" >"$WORK/node-$tag.txt"
    echo "$outcap" >"$WORK/capfile-$tag.txt"
}

# --- real-kernel consumer + capture for one mode ---
run_real_mode() {
    local mode="$1"; local tag="$2"
    create_node "$tag"
    local node; node=$(cat "$WORK/node-$tag.txt")
    local capfile; capfile=$(cat "$WORK/capfile-$tag.txt")
    sleep 1   # let hid-nintendo finish FF setup
    env -u LD_PRELOAD -u VINPUT_MODE -u VINPUT_ROLE \
        VINPUT_REAL_INPUT=deny \
        "$BUILD/ff_consumer" "$node" "$mode" >"$WORK/consumer-real-$mode.cons" 2>&1
    local cons_rc=$?
    wait "$CAP_PID" 2>/dev/null || local cap_rc=$?
    CAP_PID=""
    if [ "$cons_rc" -ne 0 ]; then fail "real-kernel consumer ($mode) exited $cons_rc"; fi
    if [ "${cap_rc:-0}" -ne 0 ]; then fail "real-kernel capture ($mode) exited ${cap_rc:-?}"; fi
    if [ ! -s "$capfile" ]; then fail "real kernel ($mode) produced no capture output"; fi
    cp "$capfile" "$WORK/real-$mode.cap"
}

# --- libvirtualinput consumer + capture for one mode ---
run_vinput_mode() {
    local mode="$1"
    PRE="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so"
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
        "$BUILD/ff_kernel_capture" "$CAP_SECS" >"$WORK/vinput-$mode.cap" 2>"$WORK/vinput-$mode.err" &
    CAP_PID=$!
    for _ in $(seq 1 200); do grep -q '^READY' "$WORK/vinput-$mode.cap" 2>/dev/null && break; sleep 0.05; done
    if ! grep -q '^READY' "$WORK/vinput-$mode.cap" 2>/dev/null; then
        kill "$CAP_PID" 2>/dev/null || true
        wait "$CAP_PID" 2>/dev/null || true
        CAP_PID=""
        fail "libvirtualinput ($mode): capture did not signal READY"; cat "$WORK/vinput-$mode.err" >&2
    fi
    # NOTE: /dev/input/event1000 does not exist on the filesystem; the consumer
    # (VINPUT_ROLE=consumer) opens it via libvinput-preload.so interception,
    # which connects to vinputd's virtual device.  Do not test for its
    # filesystem existence.
    # Virtual consumer uses the synthetic /dev/input/event1000 node created by
    # vinputd; it must never fall back to a real /dev/input/eventN device.
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
        "$BUILD/ff_consumer" /dev/input/event1000 "$mode" >"$WORK/consumer-vinput-$mode.cons" 2>&1
    local cons_rc=$?
    wait "$CAP_PID" 2>/dev/null || local cap_rc=$?
    CAP_PID=""
    if [ "$cons_rc" -ne 0 ]; then fail "libvirtualinput consumer ($mode) exited $cons_rc"; fi
    if [ "${cap_rc:-0}" -ne 0 ]; then fail "libvirtualinput capture ($mode) exited ${cap_rc:-?}"; fi
    if [ ! -s "$WORK/vinput-$mode.cap" ]; then fail "libvirtualinput ($mode) produced no capture output"; fi
    # Restart vinputd between modes so device_id resets to 1 (event1000).
    # vinputd assigns device IDs sequentially and does not reuse freed IDs,
    # so a second capture would get event1002, breaking the consumer's
    # single-device contract.
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
    SERVER_PID=""
    sleep 0.5
    "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
    for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
    if [ ! -S "$VINPUT_SOCKET" ]; then fail "vinputd did not recreate control socket"; fi
}

# --- run both modes ---
# Start vinputd once; both modes use the same daemon.
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
if [ ! -S "$VINPUT_SOCKET" ]; then fail "vinputd did not create control socket"; fi

for mode in natural explicit; do
    run_real_mode "$mode" "$mode"
    run_vinput_mode "$mode"

    echo "=== consumer (real kernel) [$mode] ==="; cat "$WORK/consumer-real-$mode.cons"
    echo "=== consumer (libvirtualinput) [$mode] ==="; cat "$WORK/consumer-vinput-$mode.cons"
    echo "=== compare [$mode] ==="
    python3 "$HERE/../tools/ff_diff_compare.py" \
        "$WORK/real-$mode.cap" "$WORK/vinput-$mode.cap" \
        "$WORK/consumer-real-$mode.cons" "$WORK/consumer-vinput-$mode.cons"
    rc=$?
    if [ "$rc" -ne 0 ]; then exit 1; fi
done

echo "PASS ff_kernel_diff"
exit 0
