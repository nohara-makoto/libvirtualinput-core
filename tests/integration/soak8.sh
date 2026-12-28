#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# 8h soak: same daemon, 125 Hz, periodic resource sampling.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
DURATION="${1:-28800}"
FRAMES=$((125 * DURATION))
WORK="${2:-$(mktemp -d "${TMPDIR:-/tmp}/vinput-soak8.XXXXXX")}"
mkdir -p "$WORK"
LOG="$WORK/soak.log"
exec > >(tee -a "$LOG") 2>&1
echo "start $(date -Is) pid=$$ duration=${DURATION}s frames=$FRAMES"
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & DPID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer \
    "$BUILD/stability_producer" 125 "$FRAMES" "$WORK/go" >"$WORK/producer.log" 2>&1 & PPID2=$!
for _ in $(seq 1 100); do grep -q '^READY$' "$WORK/producer.log" 2>/dev/null && break; sleep 0.05; done
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$BUILD/stability_consumer" /dev/input/event1000 "$FRAMES" "$WORK/go" >"$WORK/consumer.log" 2>&1 & CPID=$!
end=$(( $(date +%s) + DURATION ))
while [ "$(date +%s)" -lt "$end" ]; do
    sleep 60
    fds=$(ls /proc/$DPID/fd 2>/dev/null | wc -l)
    rss=$(awk '/VmRSS/{print $2}' /proc/$DPID/status 2>/dev/null)
    cpu=$(ps -p "$DPID" -o %cpu= 2>/dev/null | awk '{print $1}')
    palive=$(kill -0 $PPID2 2>/dev/null && echo 1 || echo 0)
    calive=$(kill -0 $CPID 2>/dev/null && echo 1 || echo 0)
    echo "$(date -Is) daemon_fds=$fds rss_kb=$rss cpu_pct=${cpu:-0.0} producer_alive=$palive consumer_alive=$calive"
    if [ "$palive" -eq 0 ] || [ "$calive" -eq 0 ]; then
        echo "SOAK_FAIL producer_alive=$palive consumer_alive=$calive"
        exit 1
    fi
done
set +e
wait "$CPID"; crc=$?
wait "$PPID2"; prc=$?
set -e
kill "$DPID" 2>/dev/null || true
cat "$WORK/consumer.log"
echo "consumer_rc=$crc producer_rc=$prc"
if [ "$crc" -eq 0 ] && [ "$prc" -eq 0 ] && grep -q "received=$FRAMES expected=$FRAMES missing=0 dup=0" "$WORK/consumer.log"; then
    echo "SOAK_PASS"
else
    echo "SOAK_FAIL"
    exit 1
fi
echo "done $(date -Is)"