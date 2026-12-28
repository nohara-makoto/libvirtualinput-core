#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# P1 T10: unprivileged container smoke.
set -eu

: "${XDG_RUNTIME_DIR:=/run/vinput}"
: "${VINPUT_SOCKET:=$XDG_RUNTIME_DIR/control.sock}"

vinputd --socket "$VINPUT_SOCKET" >"$XDG_RUNTIME_DIR/daemon.log" 2>&1 &
d=$!
trap 'kill "$d" 2>/dev/null || true' EXIT

i=0
while [ ! -S "$VINPUT_SOCKET" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
done

vinputctl doctor --json

producer 20 >"$XDG_RUNTIME_DIR/producer.log" 2>&1 &
p=$!
i=0
while ! grep -q '^ready ' "$XDG_RUNTIME_DIR/producer.log" 2>/dev/null && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
done

LD_PRELOAD="$VINPUT_PRELOAD" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    evread /dev/input/event1000 8
LD_PRELOAD="$VINPUT_PRELOAD" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    jsread /dev/input/js1000 8
wait "$p"
echo CONTAINER_OK