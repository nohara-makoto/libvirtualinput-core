#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Unified Wayland-native Labwc session (P21 unified-rc1).
#
# Broker -> persistent virtual input -> Labwc (headless) ->
# vinput-wayland bridge -> Wayland-native terminal/menu.
#
# This script does NOT start Sunshine and does not use Xwayland.  The
# entrypoint/stack starts Sunshine after this reports READY_OK.  Environment:
#   VINPUT_PREFIX, VINPUT_SOCKET, XDG_RUNTIME_DIR, HOME,
#   WLR_RENDERER (pixman for CPU; unset/default for GPU),
#   LABWC_OUTPUT_MODE, READY_TIMEOUT.
set -u

export HOME="${HOME:-/tmp/wlhome}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/wlhome/xdg}"
export VINPUT_PREFIX="${VINPUT_PREFIX:-/opt/libvirtualinput}"
export VINPUT_SOCKET="${VINPUT_SOCKET:-$XDG_RUNTIME_DIR/control.sock}"
export VINPUT_MODE=virtual VINPUT_REAL_INPUT=deny
export LANG=C.UTF-8
export XKB_DEFAULT_LAYOUT=us
export WLR_BACKENDS=headless
export WLR_LIBINPUT_NO_EVENTS=1
# Do not export DISPLAY: Wayland-native is the standard path and Xwayland
# is not a required or implicit fallback.  The terminal wrapper also
# unsets DISPLAY and forces GDK_BACKEND=wayland.
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET

RUN_SECS="${1:-0}"
READY_TIMEOUT="${READY_TIMEOUT:-30}"
V="$VINPUT_PREFIX/current"
[ -x "$V/bin/vinputd" ] || V="$VINPUT_PREFIX"
mkdir -p -m700 "$HOME" "$XDG_RUNTIME_DIR" /tmp/.X11-unix
chmod 1777 /tmp/.X11-unix 2>/dev/null || true

CHILDREN=""
MENU_TMP=""
cleanup() {
    for pid in $CHILDREN; do kill "$pid" 2>/dev/null || true; done
    if [ -n "${DBUS_PID:-}" ]; then kill "$DBUS_PID" 2>/dev/null || true; fi
    rm -f "${MENU_TMP:-}" 2>/dev/null || true
}
trap cleanup EXIT INT TERM
fail() { echo "READY_FAIL reason=$1 stage=$2"; exit 1; }
wait_until() {
    _t=0
    while [ "$_t" -lt "$READY_TIMEOUT" ]; do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.25; _t=$((_t + 1))
    done
    return 1
}

CFG="$HOME/.config/labwc"
mkdir -p "$CFG"

TERM_BIN=""
for cand in xfce4-terminal weston-terminal; do
    if command -v "$cand" >/dev/null 2>&1; then TERM_BIN="$cand"; break; fi
done

terminal_cmd() {
    _t="$1"
    shift
    case "$_t" in
        xfce4-terminal)
            printf 'env -u DISPLAY GDK_BACKEND=wayland %s --disable-server' "$_t"
            ;;
        *)
            printf 'env -u DISPLAY GDK_BACKEND=wayland %s' "$_t"
            ;;
    esac
    if [ "$#" -gt 0 ]; then
        printf ' %s' "$*"
    fi
}

_TERM_LAUNCH="$(terminal_cmd "${TERM_BIN:-true}")"

_managed_backup() {
    _f=$1
    [ -f "$_f" ] || return 0
    grep -q '^# managed-by: aio' "$_f" 2>/dev/null && return 0
    _bak="${_f}.user.bak"
    if [ ! -e "$_bak" ]; then
        cp "$_f" "$_bak" && echo "[session-unified] preserved user config: $_bak"
    fi
}

_xml_ok() {
    python3 -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$1" 2>/dev/null
}

# Install a generated menu without clobbering user edits.  If menu.xml is one
# of our previous generations (sidecar hash matches), replace it.  If it is a
# user-edited but well-formed menu, merge the static Terminal/Files/Gamepad
# Test/Web Browser items into it and preserve everything else.  A corrupt
# menu.xml is backed up once and replaced.  menu.xml.tmp is never left behind.
_install_menu() {
    _candidate=$1
    _existing="$CFG/menu.xml"
    _sidecar="$CFG/menu.xml.aio-generated"
    _new_hash=$(sha256sum "$_candidate" | awk '{print $1}')
    if ! _xml_ok "$_candidate"; then
        echo "[session-unified] ERROR: generated menu is not valid XML: $_candidate" >&2
        return 1
    fi
    if [ ! -f "$_existing" ]; then
        mv "$_candidate" "$_existing" || return 1
        printf '%s\n' "$_new_hash" >"$_sidecar"
        echo "[session-unified] menu.xml installed (fresh)" >&2
        return 0
    fi
    _old_hash=$(sha256sum "$_existing" | awk '{print $1}')
    if [ -f "$_sidecar" ] && [ "$(cat "$_sidecar" 2>/dev/null)" = "$_old_hash" ]; then
        mv "$_candidate" "$_existing" || return 1
        printf '%s\n' "$_new_hash" >"$_sidecar"
        echo "[session-unified] menu.xml replaced (our previous generation)" >&2
        return 0
    fi
    if _xml_ok "$_existing"; then
        if python3 /usr/local/bin/aio-merge-menu.py "$_existing" "$_candidate" "$_existing.aio.new"; then
            mv "$_existing.aio.new" "$_existing" || return 1
            echo "[session-unified] menu.xml updated with missing static items; user entries preserved" >&2
            return 0
        fi
        rm -f "$_existing.aio.new"
        echo "[session-unified] ERROR: could not merge static items into existing menu.xml; preserving it" >&2
        return 1
    fi
    _corrupt="$_existing.corrupt-$(date -u +%Y%m%dT%H%M%SZ)"
    mv "$_existing" "$_corrupt" || return 1
    mv "$_candidate" "$_existing" || return 1
    printf '%s\n' "$_new_hash" >"$_sidecar"
    echo "[session-unified] menu.xml was not valid XML; backed up to $_corrupt and replaced" >&2
    return 0
}

_write_rc_xml() {
    # Managed generation only; user-owned rc.xml is handled by _install_rc_xml.
    cat > "$CFG/rc.xml.tmp" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!-- managed-by: aio-session -->
<labwc_config>
  <core>
  </core>
  <keyboard>
    <default />
    <keybind key="A-Return">
      <action name="Execute"><command>$_TERM_LAUNCH</command></action>
    </keybind>
    <keybind key="C-A-Space">
      <action name="ShowMenu"><menu>root-menu</menu></action>
    </keybind>
  </keyboard>
  <mouse>
    <default />
    <context name="Root">
      <mousebind button="Right" action="Press">
        <action name="ShowMenu"><menu>root-menu</menu></action>
      </mousebind>
    </context>
  </mouse>
</labwc_config>
EOF
    mv "$CFG/rc.xml.tmp" "$CFG/rc.xml"
}

# Seed only when missing/managed/corrupt; otherwise semantically add only the
# two agreed keybindings and preserve all user-owned settings/comments.
_install_rc_xml() {
    if [ ! -f "$CFG/rc.xml" ]; then
        _write_rc_xml
        return 0
    fi
    if grep -q 'managed-by: aio-session' "$CFG/rc.xml" 2>/dev/null; then
        _write_rc_xml
        return 0
    fi
    if ! _xml_ok "$CFG/rc.xml"; then
        _bak="$CFG/rc.xml.user.bak"
        if [ ! -e "$_bak" ]; then
            cp "$CFG/rc.xml" "$_bak" && echo "[session-unified] preserved corrupt rc.xml: $_bak"
        fi
        _write_rc_xml
        return 0
    fi
    if python3 /usr/local/bin/aio-merge-rc.py "$CFG/rc.xml" "$CFG/rc.xml.aio.new" "$_TERM_LAUNCH"; then
        mv "$CFG/rc.xml.aio.new" "$CFG/rc.xml"
        echo "[session-unified] rc.xml missing-keybinding merge; user settings preserved"
        return 0
    fi
    rm -f "$CFG/rc.xml.aio.new"
    echo "[session-unified] ERROR: rc.xml merge failed; preserving" >&2
    return 1
}

_install_autostart() {
    if [ -f "$CFG/autostart" ] && [ -s "$CFG/autostart" ] \
        && ! grep -q 'managed-by: aio-session' "$CFG/autostart" 2>/dev/null; then
        echo "[session-unified] preserving user-owned autostart"
        return 0
    fi
    {
        echo '# managed-by: aio-session'
        printf '%s\n' "$(terminal_cmd "${TERM_BIN:-true}")"
    } > "$CFG/autostart.tmp" && mv "$CFG/autostart.tmp" "$CFG/autostart" && chmod +x "$CFG/autostart"
}

# Test/fixture path: seed/merge rc.xml and autostart without starting the
# broker/compositor.  Used by the session-config mock case.
if [ "${LVI_SESSION_CONFIG_ONLY:-0}" = 1 ]; then
    _install_rc_xml || exit 3
    _install_autostart || exit 3
    echo "[session-unified] config-only OK (rc/autostart)"
    exit 0
fi

# Test/generate-only path: write the managed rc.xml without starting the
# broker/compositor.  The production path below uses _install_rc_xml.
if [ "${LVI_RC_GENERATE_ONLY:-0}" = 1 ]; then
    _write_rc_xml
    exit 0
fi

# Refuse a second compositor and stale runtime sockets from a previous
# instance in the container layer.  The entrypoint also cleans these, but
# the session is fail-closed on its own.
if pgrep -x labwc >/dev/null 2>&1; then
    echo "[session-unified] ERROR: labwc already running; refusing to start" >&2
    exit 1
fi
rm -f "$XDG_RUNTIME_DIR"/wayland-* "$XDG_RUNTIME_DIR"/*.lock "$XDG_RUNTIME_DIR/control.sock"
if pgrep -x vinputd >/dev/null 2>&1; then
    kill "$(pgrep -x vinputd | head -1)" 2>/dev/null || true
    sleep 0.5
fi
rm -f "$XDG_RUNTIME_DIR/control.sock"

# D-Bus session
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax)"
    DBUS_PID="${DBUS_SESSION_BUS_PID:-}"
fi
echo "dbus=${DBUS_SESSION_BUS_ADDRESS:-none}"

# Broker and persistent input profiles
[ -x "$V/bin/vinputd" ] || fail broker-binary-missing broker
"$V/bin/vinputd" --socket "$VINPUT_SOCKET" >"$HOME/vinputd.log" 2>&1 &
DPID=$!; CHILDREN="$CHILDREN $DPID"
wait_until test -S "$VINPUT_SOCKET" || fail broker-socket broker
for prof in vinput-keyboard-v1 vinput-mouse-rel-v1 vinput-mouse-abs-v1 vinput-gamepad0-v1; do
    "$V/bin/vinputctl" persist create "$prof" >/dev/null 2>&1 || true
done
echo "broker ready pid=$DPID"

# Labwc configuration: minimal Openbox-like desktop, Wayland-native terminal,
# generated menu with Gamepad Test.  Xwayland is intentionally not used.
# Fresh/missing seed or managed rewrite; user-owned rc.xml gets only the agreed
# missing keybindings, with all other settings/comments preserved.
_install_rc_xml || exit 3

# Generate the full root menu (static Terminal/File Manager/Gamepad Test
# plus installed application categories).  The helper uses the pinned
# labwc-menu-generator when present and a normal .desktop fallback when it is
# absent (the clean AIO image does not ship the generator).  The candidate is
# XML-validated and installed atomically; user edits are preserved/merged.
MENU_TMP="$CFG/menu.xml.tmp"
if LANG=C.UTF-8 LABWC_TERMINAL="$TERM_BIN" /usr/bin/python3 \
        /usr/local/bin/labwc-menu-pipe.py full > "$MENU_TMP" \
        2>"$HOME/menu-gen.log"; then
    :
else
    echo "[session-unified] menu generation failed (see $HOME/menu-gen.log); using fallback menu" >&2
    cat > "$MENU_TMP" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_menu>
  <menu id="root-menu">
    <item label="Terminal">
      <action name="Execute"><command>env -u DISPLAY GDK_BACKEND=wayland xfce4-terminal --disable-server</command></action>
    </item>
    <item label="File Manager">
      <action name="Execute"><command>thunar</command></action>
    </item>
    <item label="Gamepad Test">
      <action name="Execute"><command>gamepad_tester</command></action>
    </item>
  </menu>
</openbox_menu>
XML
fi
if _install_menu "$MENU_TMP"; then
    :
else
    echo "[session-unified] ERROR: menu install failed; existing menu preserved" >&2
fi
rm -f "$MENU_TMP"
MENU_TMP=""

# Autostart: seed/missing/managed rewrite; a non-empty user-owned file is
# preserved (no per-start replacement/backup).
_install_autostart

# Consumer preload for Labwc and its children.  The bridge forwards only
# keyboard+pointer; SDL/gamepad enumeration uses the udev shim in this
# consumer scope.
VI_LIB="$V/lib"
if [ -e "$VI_LIB/libvinput-preload.so" ] && [ -e "$VI_LIB/i386/libvinput-preload.so" ]; then
    case ":${LD_LIBRARY_PATH:-}:" in
        *":$VI_LIB:"*|*":$VI_LIB/i386:"*) : ;;
        *) export LD_LIBRARY_PATH="$VI_LIB:$VI_LIB/i386${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
    esac
    case ":${LD_PRELOAD:-}:" in
        *":libvinput-preload.so:"*) : ;;
        *) export LD_PRELOAD="libvinput-preload.so${LD_PRELOAD:+:$LD_PRELOAD}" ;;
    esac
    if [ -e "$VI_LIB/libvinput-udev.so" ] || [ -e "$VI_LIB/i386/libvinput-udev.so" ]; then
        case ":${LD_PRELOAD:-}:" in
            *":libvinput-udev.so:"*) : ;;
            *) export LD_PRELOAD="$LD_PRELOAD:libvinput-udev.so" ;;
        esac
    fi
else
    case ":${LD_PRELOAD:-}:" in
        *":$VI_LIB/libvinput-preload.so:"*) : ;;
        *) export LD_PRELOAD="$VI_LIB/libvinput-preload.so${LD_PRELOAD:+:$LD_PRELOAD}" ;;
    esac
    if [ -e "$VI_LIB/libvinput-udev.so" ]; then
        case ":${LD_PRELOAD:-}:" in
            *":libvinput-udev.so:"*) : ;;
            *) export LD_PRELOAD="$LD_PRELOAD:$VI_LIB/libvinput-udev.so" ;;
        esac
    fi
fi
export VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny

# Labwc (headless).  WLR_RENDERER is unset for GPU (default/NVIDIA) and
# pixman for CPU; the entrypoint sets it per mode.
labwc >"$HOME/labwc.log" 2>&1 &
LPID=$!; CHILDREN="$CHILDREN $LPID"

# Detect the actual compositor socket; do not hardcode wayland-0/1.
SOCK=""
_t=0
while [ $_t -lt $((READY_TIMEOUT * 4)) ]; do
    for f in "$XDG_RUNTIME_DIR"/wayland-*; do
        case "$f" in *.lock) continue;; esac
        [ -S "$f" ] && SOCK="${f##*/}" && break
    done
    [ -n "$SOCK" ] && break
    sleep 0.25; _t=$((_t + 1))
done
[ -n "$SOCK" ] || fail labwc-socket labwc
export WAYLAND_DISPLAY="$SOCK"
echo "labwc ready pid=$LPID socket=$SOCK renderer=${WLR_RENDERER:-default}"

# Input bridge (keyboard/pointer -> Wayland seat).  Fail closed if the
# bridge is missing or not ready; Sunshine must not start without input.
VINPUT_WAYLAND_BIN="${VINPUT_WAYLAND_BIN:-$V/bin/vinput-wayland}"
if [ ! -x "$VINPUT_WAYLAND_BIN" ]; then
    fail vinput-wayland-missing bridge
fi
BRIDGE_LOG="$HOME/bridge.log"
: > "$BRIDGE_LOG" 2>/dev/null || fail bridge-log-unwritable bridge
LD_PRELOAD="$LD_PRELOAD" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    VINPUT_REAL_INPUT=deny \
    "$VINPUT_WAYLAND_BIN" >"$BRIDGE_LOG" 2>&1 &
BPID=$!; CHILDREN="$CHILDREN $BPID"
bridge_ready=0
_t=0
while [ $_t -lt 40 ]; do
    grep -q "ready (seat=" "$BRIDGE_LOG" 2>/dev/null && { bridge_ready=1; break; }
    kill -0 "$BPID" 2>/dev/null || break
    sleep 0.25; _t=$((_t + 1))
done
if [ "$bridge_ready" != 1 ]; then
    echo "[session-unified] ERROR: vinput-wayland not ready; log follows" >&2
    cat "$BRIDGE_LOG" >&2 || true
    fail bridge-not-ready bridge
fi
echo "bridge ready pid=$BPID bin=$VINPUT_WAYLAND_BIN"

# Terminal autostart (Wayland-native).  The menu also has Gamepad Test.
if [ -n "$TERM_BIN" ]; then
    wait_until pgrep -x "$TERM_BIN" >/dev/null 2>&1 \
        || echo "[session-unified] WARN: $TERM_BIN not yet running (see $HOME/labwc.log)" >&2
fi

# Optional output mode (e.g. 1920x1080 or 1920x1080@120).
if [ -n "${LABWC_OUTPUT_MODE:-}" ]; then
    _attempt=0
    until wlr-randr --output HEADLESS-1 --custom-mode "$LABWC_OUTPUT_MODE" >/dev/null 2>&1; do
        _attempt=$((_attempt + 1))
        if [ "$_attempt" -ge 40 ]; then
            echo "[session-unified] WARN: could not apply output mode $LABWC_OUTPUT_MODE; continuing at default" >&2
            break
        fi
        sleep 0.5
    done
    echo "output mode requested: $LABWC_OUTPUT_MODE"
fi

echo "READY_OK mode=${LVI_MODE:-unknown} display=native-wayland broker=$VINPUT_SOCKET socket=$SOCK"
if [ "$RUN_SECS" != "0" ]; then sleep "$RUN_SECS"; else wait; fi