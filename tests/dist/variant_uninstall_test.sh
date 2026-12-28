#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P6 release check: install both variants side by side, switch `current`,
# refuse uninstall while in use, and cleanly uninstall each variant.
# Usage: tests/dist/variant_uninstall_test.sh STANDARD_TARBALL WAYLAND_TARBALL
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
STD_TARBALL="${1:-$ROOT/dist/libvirtualinput-0.1.0-linux-amd64.tar.gz}"
WL_TARBALL="${2:-$ROOT/dist/libvirtualinput-0.1.0-linux-amd64-wayland.tar.gz}"
[ -f "$STD_TARBALL" ] && [ -f "$WL_TARBALL" ] || { echo "SKIP variant_uninstall (tarballs missing)"; exit 77; }

W="$(mktemp -d "${TMPDIR:-/tmp}/vinput-variant.XXXXXX")"
PREFIX="$W/prefix"
RUN="$W/run"
mkdir -p "$RUN"
DAEMONS=()
cleanup() {
    for p in "${DAEMONS[@]}"; do kill "$p" 2>/dev/null || true; done
    wait 2>/dev/null || true
    [ "${KEEP_EVIDENCE:-0}" = 1 ] || rm -rf "$W"
}
trap cleanup EXIT

NPASS=0; NFAIL=0
ok() { echo "PASS $*"; NPASS=$((NPASS+1)); }
bad() { echo "FAIL $*"; NFAIL=$((NFAIL+1)); }
extract() { # tarball dest
    local t="$1" d="$2"
    mkdir -p "$d"
    tar xzf "$t" -C "$d"
    find "$d" -mindepth 1 -maxdepth 1 -type d | head -1
}
STD_DIR="$(extract "$STD_TARBALL" "$W/std")"
WL_DIR="$(extract "$WL_TARBALL" "$W/wl")"
STD_ID="$(cat "$STD_DIR/VERSION")"
WL_ID="$(cat "$WL_DIR/VERSION")"
echo "standard=$STD_ID wayland=$WL_ID"

install() { # dir
    "$1/scripts/install.sh" --prefix "$PREFIX" --link-current >/tmp/opencode/variant-install.log 2>&1
}
current() { readlink "$PREFIX/libvirtualinput/current" 2>/dev/null || true; }
start_daemon() { # id -> sets DAEMON_PID/SOCK
    local id="$1" sock="$RUN/$1.sock"
    "$PREFIX/libvirtualinput/$id/bin/vinputd" --socket "$sock" >"$RUN/$1.log" 2>&1 &
    DAEMON_PID=$!
    DAEMONS+=("$DAEMON_PID")
    SOCK="$sock"
    local i
    for i in $(seq 1 100); do [ -S "$sock" ] && return 0; sleep 0.05; done
    return 1
}
stop_daemon() {
    [ -n "${DAEMON_PID:-}" ] && kill "$DAEMON_PID" 2>/dev/null || true
    wait "${DAEMON_PID:-0}" 2>/dev/null || true
    DAEMON_PID=""
}
doctor() { # id
    "$PREFIX/libvirtualinput/$1/bin/vinputctl" --socket "$SOCK" doctor >/dev/null 2>&1
}

# 1) install standard, switch current, run it.
install "$STD_DIR" && [ "$(current)" = "$STD_ID" ] && ok "install-standard-current" || bad "install-standard-current"
if start_daemon "$STD_ID"; then
    doctor "$STD_ID" && ok "standard-doctor" || bad "standard-doctor"
    stop_daemon
else
    bad "standard-daemon-start"
fi

# 2) install wayland beside it, switch current, run it.
install "$WL_DIR" && [ -d "$PREFIX/libvirtualinput/$STD_ID" ] && [ -d "$PREFIX/libvirtualinput/$WL_ID" ] \
    && ok "variants-coexist" || bad "variants-coexist"
install "$WL_DIR" && [ "$(current)" = "$WL_ID" ] && ok "switch-current-wayland" || bad "switch-current-wayland"
if start_daemon "$WL_ID"; then
    doctor "$WL_ID" && ok "wayland-doctor" || bad "wayland-doctor"
    stop_daemon
else
    bad "wayland-daemon-start"
fi

# 3) uninstall while running must be refused; after stop it must succeed.
if start_daemon "$WL_ID"; then
    if "$WL_DIR/scripts/uninstall.sh" --prefix "$PREFIX" "$WL_ID" >/tmp/opencode/variant-uninstall-running.log 2>&1; then
        bad "uninstall-running-refused"
    else
        ok "uninstall-running-refused"
    fi
    stop_daemon
fi
"$WL_DIR/scripts/uninstall.sh" --prefix "$PREFIX" "$WL_ID" >/tmp/opencode/variant-uninstall.log 2>&1 \
    && [ ! -e "$PREFIX/libvirtualinput/$WL_ID" ] && ok "uninstall-wayland-clean" || bad "uninstall-wayland-clean"
[ "$(current)" = "$STD_ID" ] && ok "current-kept-standard" || bad "current-kept-standard ($(current))"

# 4) reinstall wayland, switch back to standard, refuse/remove standard while running.
install "$WL_DIR" && [ "$(current)" = "$WL_ID" ] || bad "reinstall-wayland"
install "$STD_DIR" && [ "$(current)" = "$STD_ID" ] || bad "switch-back-standard"
if start_daemon "$STD_ID"; then
    if "$STD_DIR/scripts/uninstall.sh" --prefix "$PREFIX" "$STD_ID" >/tmp/opencode/variant-uninstall-running2.log 2>&1; then
        bad "uninstall-standard-running-refused"
    else
        ok "uninstall-standard-running-refused"
    fi
    stop_daemon
fi
"$STD_DIR/scripts/uninstall.sh" --prefix "$PREFIX" "$STD_ID" >/tmp/opencode/variant-uninstall2.log 2>&1 \
    && [ ! -e "$PREFIX/libvirtualinput/$STD_ID" ] && ok "uninstall-standard-clean" || bad "uninstall-standard-clean"
[ "$(current)" = "$WL_ID" ] && ok "current-kept-wayland" || bad "current-kept-wayland ($(current))"

# 5) final uninstall of the last variant removes current and both dirs.
"$WL_DIR/scripts/uninstall.sh" --prefix "$PREFIX" "$WL_ID" >/tmp/opencode/variant-uninstall3.log 2>&1 \
    && [ ! -e "$PREFIX/libvirtualinput/$WL_ID" ] && [ ! -e "$PREFIX/libvirtualinput/current" ] \
    && ok "uninstall-last-clean" || bad "uninstall-last-clean"

echo "---- $NPASS passed, $NFAIL failed ----"
[ "$NFAIL" = 0 ] && exit 0
exit 1
