#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# aio-sunshine-conf-merge.sh CONF ENCODER GAMEPAD PORT CSRF_ORIGINS STATE
#
# Merge managed Sunshine keys into an existing config while preserving every
# non-managed user line.  Atomic replace; no per-start backup.  Fails closed
# (exit 3, leaves CONF untouched) when the existing file contains content that
# is not a comment/blank/key=value line, so a damaged user file is never
# silently overwritten.
set -u
CONF=${1:?conf}; ENCODER=${2:?encoder}; GAMEPAD=${3:?gamepad}; PORT=${4:?port}
CSRF_ORIGINS=${5:?csrf}; STATE=${6:?state}
tmp="$CONF.aio.tmp"
new="$CONF.aio.new"
managed_re='^[[:space:]]*(capture|encoder|gamepad|controller|keyboard|mouse|system_tray|upnp|global_prepared|file_state|log_path|pkey|cert|port|switch_rumble_mode|csrf_allowed_origins)[[:space:]]*='

if [ -f "$CONF" ]; then
    if grep -vE '^[[:space:]]*(#|$)' "$CONF" 2>/dev/null | grep -qvE '^[A-Za-z0-9_.-]+[[:space:]]*='; then
        echo "aio-sunshine-conf-merge: $CONF has non key=value content; refusing to overwrite" >&2
        exit 3
    fi
    grep -vE "$managed_re" "$CONF" > "$tmp" 2>/dev/null || true
else
    : > "$tmp"
fi

{
    echo "# managed-by: aio-entrypoint"
    echo "# mode/encoder/ports are managed by the AIO entrypoint; other settings above are preserved."
    cat "$tmp"
    echo "capture = wlr"
    echo "encoder = $ENCODER"
    echo "gamepad = $GAMEPAD"
    echo "controller = enabled"
    echo "keyboard = enabled"
    echo "mouse = enabled"
    echo "system_tray = disabled"
    echo "upnp = disabled"
    echo "global_prepared = true"
    echo "file_state = $STATE/sunshine-state.json"
    echo "log_path = $STATE/sunshine.log"
    echo "pkey = $STATE/pkey"
    echo "cert = $STATE/cert"
    echo "port = $PORT"
    [ -n "${SUNSHINE_SWITCH_RUMBLE_MODE:-}" ] && echo "switch_rumble_mode = $SUNSHINE_SWITCH_RUMBLE_MODE"
    echo "csrf_allowed_origins = $CSRF_ORIGINS"
} > "$new" && mv "$new" "$CONF"
rm -f "$tmp"