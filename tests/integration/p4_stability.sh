#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P4 stability & resource reclamation evaluation.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-p4stab.XXXXXX")"
SERVER_PID=""
P=""
C=""
FAIL=0

cleanup() {
    [ -n "$P" ] && kill -9 "$P" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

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
}

start_daemon || { echo "FAIL daemon"; exit 1; }
export PATH="$ROOT/target/debug:$PATH"

base_fds=$(ls "/proc/$SERVER_PID/fd" 2>/dev/null | wc -l)
base_rss=$(awk '/VmRSS/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)
base_thr=$(awk '/Threads/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)

# 1. 125 Hz x 10 s = 1250 frames stability + latency test
rm -f "$WORK/go"
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    "$BUILD/stability_producer" 125 1250 "$WORK/go" >"$WORK/p.log" 2>&1 &
P=$!
for _ in $(seq 1 100); do
    grep -q '^READY$' "$WORK/p.log" 2>/dev/null && break
    sleep 0.05
done
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    timeout 20 "$BUILD/stability_consumer" /dev/input/event1000 1250 "$WORK/go" >"$WORK/c.out" 2>"$WORK/c.err"
crc=$?
wait "$P" 2>/dev/null || true
P=""
cat "$WORK/c.out"
if [ "$crc" -eq 0 ] && grep -qx 'received=1250 expected=1250 missing=0 dup=0.*' "$WORK/c.out"; then
    echo "PASS 125Hz 1250 frames zero loss/dup"
else
    echo "FAIL 125Hz 1250 frames"; cat "$WORK/c.err" >&2; FAIL=1
fi

# 2. 50 reconnect cycles: verify FD, thread, and steady-state RSS reclamation
for i in $(seq 1 50); do
    node=$(printf '/dev/input/event%u' $((1000 + 2 * i)))
    rm -f "$WORK/go"
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
        "$BUILD/stability_producer" 500 50 "$WORK/go" >"$WORK/p2_$i.log" 2>&1 &
    P=$!
    for _ in $(seq 1 100); do
        grep -q '^READY$' "$WORK/p2_$i.log" 2>/dev/null && break
        sleep 0.05
    done
    LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
        timeout 5 "$BUILD/stability_consumer" "$node" 50 "$WORK/go" >"$WORK/c2_$i.out" 2>"$WORK/c2_$i.err"
    rc_c=$?
    grep -qx 'received=50 expected=50 missing=0 dup=0.*' "$WORK/c2_$i.out" || { echo "FAIL reconnect cycle $i ($node) rc=$rc_c out=[$(cat "$WORK/c2_$i.out")] err=[$(cat "$WORK/c2_$i.err")]"; FAIL=1; }
    wait "$P" 2>/dev/null || true
    P=""
    if [ "$i" -eq 1 ]; then
        mid_fds=$(ls "/proc/$SERVER_PID/fd" 2>/dev/null | wc -l)
        mid_rss=$(awk '/VmRSS/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)
        mid_thr=$(awk '/Threads/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)
    fi
done
sleep 0.5
end_fds=$(ls "/proc/$SERVER_PID/fd" 2>/dev/null | wc -l)
end_rss=$(awk '/VmRSS/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)
end_thr=$(awk '/Threads/{print $2}' "/proc/$SERVER_PID/status" 2>/dev/null)
echo "reconnect 50x: base(fds=$base_fds rss=${base_rss}KB thr=$base_thr) cycle1(fds=$mid_fds rss=${mid_rss}KB thr=$mid_thr) end(fds=$end_fds rss=${end_rss}KB thr=$end_thr)"
if [ "$end_fds" -le "$((base_fds + 2))" ]; then
    echo "PASS reconnect FD reclamation"
else
    echo "FAIL reconnect FD reclamation"; FAIL=1
fi
if [ "$end_thr" -le "$((base_thr + 1))" ]; then
    echo "PASS reconnect thread reclamation"
else
    echo "FAIL reconnect thread reclamation"; FAIL=1
fi
if [ "$end_rss" -le "$((mid_rss + 128))" ]; then
    echo "PASS reconnect steady-state RSS stability"
else
    echo "FAIL reconnect steady-state RSS stability"; FAIL=1
fi

# 3. FF timeout & stale timer standard uinput handshake
stop_daemon
start_daemon || { echo "FAIL daemon 3b"; exit 1; }
LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=both \
    "$BUILD/uinput_ff_test" /dev/input/event1000 >"$WORK/ff.out" 2>"$WORK/ff.err"
if [ $? -eq 0 ] && grep -qx 'uinput ff ok' "$WORK/ff.out"; then
    echo "PASS FF handshake & feedback"
else
    echo "FAIL FF handshake & feedback"; cat "$WORK/ff.err" >&2; FAIL=1
fi
stop_daemon

[ "$FAIL" -ne 0 ] && echo "logs: $WORK" || rm -rf "$WORK"
exit "$FAIL"