#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Sourced by integration tests.  Ensures target/debug/vinputd is rebuilt from the
# current sources before a test runs, so a stale broker cannot mask a code change
# (the p10_switch_pro/IMU false-PASS root cause).
#
# Detects changes to crates/**.rs, Cargo.toml and Cargo.lock.  Serialises rebuilds
# across parallel CTest workers with an atomic mkdir lock.  If the lock cannot be
# acquired within the timeout the function FAILS (it never proceeds unlocked and
# never removes a lock it does not own).  Records the broker SHA256 on stderr.
#
# Usage:  source "$(dirname "$0")/_broker_guard.sh"
#         vinput_ensure_broker "$ROOT" || exit 1
vinput_ensure_broker() {
    local root="$1"
    local broker="$root/target/debug/vinputd"
    local lock="$root/target/.vinput_broker_build.lock"
    local have_lock=0

    # Fast path: broker exists and is newer than every relevant input.
    if [ -x "$broker" ]; then
        local newer
        newer="$(find "$root/crates" "$root/Cargo.toml" "$root/Cargo.lock" \
                     \( -name '*.rs' -o -name 'Cargo.toml' -o -name 'Cargo.lock' \) \
                     -newer "$broker" -print -quit 2>/dev/null)"
        [ -z "$newer" ] && return 0
    fi

    mkdir -p "$(dirname "$lock")"
    # Acquire the lock; on timeout, fail (do NOT touch a lock we don't own).
    local waited=0
    while ! mkdir "$lock" 2>/dev/null; do
        sleep 0.1
        waited=$((waited + 1))
        if [ "$waited" -gt 600 ]; then
            echo "vinput: timed out waiting for broker build lock; another worker may be stuck" >&2
            return 1
        fi
    done
    have_lock=1

    # Re-check after acquiring: another worker may have just built it.
    if [ -x "$broker" ]; then
        local newer
        newer="$(find "$root/crates" "$root/Cargo.toml" "$root/Cargo.lock" \
                     \( -name '*.rs' -o -name 'Cargo.toml' -o -name 'Cargo.lock' \) \
                     -newer "$broker" -print -quit 2>/dev/null)"
        if [ -z "$newer" ]; then rmdir "$lock" 2>/dev/null; have_lock=0; return 0; fi
    fi

    echo "vinput: rebuilding stale/missing debug broker ($broker)" >&2
    if ! command -v "${CARGO:-cargo}" >/dev/null 2>&1; then
        echo "vinput: cargo not found; cannot rebuild broker" >&2
        rmdir "$lock" 2>/dev/null
        return 1
    fi
    ( cd "$root" && "${CARGO:-cargo}" build --locked ) >&2 || {
        echo "vinput: cargo build --locked failed" >&2
        [ "$have_lock" = 1 ] && rmdir "$lock" 2>/dev/null
        return 1
    }
    [ "$have_lock" = 1 ] && rmdir "$lock" 2>/dev/null
    [ -x "$broker" ] || return 1
    echo "vinput: broker SHA256 $(sha256sum "$broker" | awk '{print $1}')" >&2
    return 0
}