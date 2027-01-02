#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Run a consumer app with the virtual input device exposed to it.
# Used by desktop entries so SDL/GL apps see the virtual gamepad/keyboard/mouse
# while real host input stays denied in this consumer scope.
set -u
SOCK="${VINPUT_SOCKET:-${XDG_RUNTIME_DIR:-/tmp/aio-runtime}/control.sock}"
exec /opt/libvirtualinput/current/bin/vinputctl run \
    --role=consumer \
    --real-input=deny \
    --socket "$SOCK" \
    -- "$@"
