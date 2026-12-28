#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P11 upstream vibration compatibility comparison: Switch Pro (UHID) vs
# Xbox360 (uinput FF) via unmodified libvirtualhid 53e1a949.
#
# Same SDL2 rumble timeline program drives both paths through libvirtualinput
# (virtual mode) and the unmodified upstream libvirtualhid adapter.  Records
# SDL CALL/END times (CLOCK_MONOTONIC) and the upstream callback values
# (low/high + raw report, with CLOCK_MONOTONIC timestamps from the probe)
# so the two paths can be compared side by side.
# The comparison table and the pass/fail decision are generated from the
# captured logs by tests/tools/p11_ff_upstream_validate.py.
#
# Environment:
#   VINPUT_LVH_ADAPTER   path to the upstream adapter probe
#                        (default: /tmp/opencode/lvh_compare_probe).
#                        Build/verify it with
#                        tests/upstream/build_lvh_rumble_compare_probe.sh
#                        and pass the printed path explicitly.
#   VINPUT_BUILD_DIR     libvirtualinput build directory
#   P11_FF_WORK          working directory for logs
#   VINPUT_FF_MUTATION  none (default) | amplitude | swap | drop_callback |
#                        drop_stop | sdl_error | bad_device | adapter_exit
#
# Exit 0 when both paths validated, 1 on validation failure, 77 (SKIP)
# when the environment is not usable (no adapter binary, no vinputd,
# no SDL device).  The test does not require real /dev/uhid or
# /dev/uinput.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
ADAPTER="${VINPUT_LVH_ADAPTER:-/tmp/opencode/lvh_compare_probe}"
W="${P11_FF_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/vinput-upcmp.XXXXXX")}"
VDAEMON="$ROOT/target/debug/vinputd"
SDLTIMELINE="$BUILD/sdl_rumble_timeline"
VALIDATE="$ROOT/tests/tools/p11_ff_upstream_validate.py"
MUTATE="$ROOT/tests/tools/p11_ff_upstream_mutate.py"

SWITCH_PAD="Nintendo Switch Pro Controller"
XBOX_PAD="Xbox 360 Controller"
MUTATION="${VINPUT_FF_MUTATION:-none}"
EXPECTED_REASON=""

die_skip() {
    echo "SKIP p11_ff_upstream_compare ($1)"
    exit 77
}

require_executable() {
    if [ ! -x "$1" ]; then
        die_skip "missing executable: $1"
    fi
}
require_file() {
    if [ ! -f "$1" ]; then
        die_skip "missing file: $1"
    fi
}

require_executable "$ADAPTER"
require_executable "$VDAEMON"
require_executable "$SDLTIMELINE"
require_file "$VALIDATE"
require_file "$MUTATE"
command -v python3 >/dev/null 2>&1 || die_skip "python3 not found"

case "$MUTATION" in
    none|amplitude|swap|drop_callback|drop_stop|sdl_error|bad_device|adapter_exit) ;;
    *) die_skip "unknown VINPUT_FF_MUTATION: $MUTATION" ;;
esac

case "$MUTATION" in
    amplitude) EXPECTED_REASON="x360 callback set mismatch" ;;
    swap) EXPECTED_REASON="switch raw L/R mismatch for case low-only" ;;
    drop_callback) EXPECTED_REASON="missing rumble callback for case low-only" ;;
    drop_stop) EXPECTED_REASON="missing zero rumble callback for case amp-0" ;;
    sdl_error) EXPECTED_REASON="SDL API error" ;;
    bad_device) EXPECTED_REASON="missing PAD line" ;;
    # The adapter is launched with a short hold (1s): amp-0/amp-10
    # callbacks are emitted before the adapter dies; amp-25 is the
    # first case with no callback.
    adapter_exit) EXPECTED_REASON="missing rumble callback for case amp-25" ;;
    none) EXPECTED_REASON="" ;;
esac

echo "### P11 upstream vibration compatibility comparison (libvirtualhid 53e1a949, unmodified)"
echo "Profiles: switch (UHID 0x10) vs x360 (uinput FF)"
echo "Mutation: $MUTATION"
echo "Work dir: $W"
echo

# run <profile> <pad> [adapter args...]
run_path() {
    local profile="$1"; local pad="$2"; shift 2
    local dir="$W/$profile"
    mkdir -p "$dir"
    local server_pid="" adapter_pid=""
    local tl_rc=0
    cleanup() {
        local rc=$?
        [ -n "$adapter_pid" ] && kill "$adapter_pid" 2>/dev/null
        [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null
        return $rc
    }
    trap cleanup EXIT
    export XDG_RUNTIME_DIR="$dir/run"; mkdir -p -m700 "$XDG_RUNTIME_DIR"
    export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
    unset SDL_JOYSTICK_DEVICE
    "$VDAEMON" --socket "$VINPUT_SOCKET" >"$dir/daemon.log" 2>&1 & server_pid=$!
    for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
    if [ ! -S "$VINPUT_SOCKET" ]; then
        echo "FAIL: $profile: vinputd socket not created"
        exit 1
    fi
    local pre="$BUILD/libvinput-preload.so"
    local udev="$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so"
    # Producer side: the unmodified upstream adapter probe creates the
    # device (UHID for switch, uinput for x360).  Its output lines already
    # carry CLOCK_MONOTONIC timestamps.
    env LD_PRELOAD="$pre" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
        "$ADAPTER" "$profile" "$@" >"$dir/adapter.log" 2>&1 & adapter_pid=$!
    local hold_ok=0
    for _ in $(seq 1 100); do
        grep -q 'Holding' "$dir/adapter.log" 2>/dev/null && { hold_ok=1; break; }
        kill -0 "$adapter_pid" 2>/dev/null || break
        sleep 0.05
    done
    if [ "$hold_ok" != 1 ]; then
        echo "FAIL: $profile: adapter did not report Holding (see $dir/adapter.log)"
        exit 1
    fi
    # Consumer side: SDL timeline drives the same device.
    # SDL_JOYSTICK_HIDAPI=0 pins the evdev backend: this test compares the
    # kernel/broker evdev-FF encoding path (the HIDAPI path added in P16b
    # encodes rumble in the HIDAPI driver and is covered separately).
    env LD_PRELOAD="$udev" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
        SDL_JOYSTICK_HIDAPI=0 \
        VINPUT_TEST_PAD_NAME="$pad" \
        "$SDLTIMELINE" >"$dir/timeline.out" 2>&1
    tl_rc=$?
    echo "$tl_rc" >"$dir/timeline.rc"
    # The adapter must survive until the whole test (timeline) has finished.
    # Give it a short grace period so rumble entries triggered by the end
    # of the timeline (the last stop can lag the timeline end) are
    # captured before the adapter is killed.
    sleep 1
    if ! kill -0 "$adapter_pid" 2>/dev/null; then
        if [ "$MUTATION" != "adapter_exit" ]; then
            echo "FAIL: $profile: adapter exited before the timeline finished (see $dir/adapter.log)"
            exit 1
        fi
    fi
    kill "$adapter_pid" 2>/dev/null
    kill "$server_pid" 2>/dev/null
    trap - EXIT
}

PAD_SWITCH="$SWITCH_PAD"
PAD_XBOX="$XBOX_PAD"
ADAPTER_ARGS=()
if [ "$MUTATION" == "bad_device" ]; then
    PAD_SWITCH="No Such Pad"
fi
if [ "$MUTATION" == "adapter_exit" ]; then
    ADAPTER_ARGS=(--hold-seconds 1)
fi
run_path switch "$PAD_SWITCH" "${ADAPTER_ARGS[@]}"
run_path x360 "$PAD_XBOX" "${ADAPTER_ARGS[@]}"

# Apply a log-level mutation (amplitude, swap, drop_callback, drop_stop,
# sdl_error) after the base capture.
if [ "$MUTATION" != "none" ] && [ "$MUTATION" != "bad_device" ] && [ "$MUTATION" != "adapter_exit" ]; then
    python3 "$MUTATE" "$W" "$MUTATION"
fi

# Generate the comparison table and the pass/fail decision from the logs.
python3 "$VALIDATE" "$W" >"$W/validator.out" 2>&1
vrc=$?
cat "$W/validator.out"

if [ "$MUTATION" == "none" ]; then
    if [ "$vrc" != 0 ]; then
        echo "RESULT: FAIL (validator exit $vrc)"
        exit 1
    fi
    echo "RESULT: PASS (validator exit 0)"
    exit 0
fi

# Mutation modes must FAIL the validator.
if [ "$vrc" != 1 ]; then
    echo "RESULT: FAIL (expected validator FAIL for mutation $MUTATION, got exit $vrc)"
    exit 1
fi
if [ -n "$EXPECTED_REASON" ] && ! grep -qF "$EXPECTED_REASON" "$W/validator.out"; then
    echo "RESULT: FAIL (mutation $MUTATION did not produce expected reason: $EXPECTED_REASON)"
    echo "--- validator output ---"
    cat "$W/validator.out"
    exit 1
fi
echo "RESULT: FAIL (mutation $MUTATION detected, expected reason present)"
exit 1
