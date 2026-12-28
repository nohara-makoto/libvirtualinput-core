#!/bin/bash
# gamepad-switch-observe.sh — read-only observer for P19 A/B and simultaneous tests.
# Runs inside lvi-accept-unified-gpu as vinput.  It does NOT inject input,
# restart Sunshine/vinputd/Labwc, or change product configuration.  It logs
# vinputctl device adds/removes and periodic snapshots, the improved SDL2 watcher
# (UTC timestamps, instance IDs, paths/GUIDs, add/remove/button/axis/hat/sensor
# events), Sunshine new lines, and ss connection snapshots.  Stop it with
#   touch /tmp/gamepad-observe-<label>.stop
# for a graceful final snapshot, or SIGTERM for emergency cleanup.
#
# Usage (inside the container):
#   gamepad-switch-observe.sh <label> [duration_seconds]
# Example:
#   gamepad-switch-observe.sh ab-test 900
#
# Host-side copy of the logs:
#   podman cp lvi-accept-unified-gpu:/tmp/gamepad-observe-<label>-* ./evidence/
set -u
LABEL=${1:-run}
DURATION=${2:-600}
OUT=/tmp/gamepad-observe-${LABEL}-$(date -u +%Y%m%dT%H%M%SZ)
STOPFILE=/tmp/gamepad-observe-${LABEL}.stop
mkdir -p "$OUT"
rm -f "$STOPFILE"
SOCKET=/tmp/wlhome/xdg/control.sock
PRELOAD=/opt/libvirtualinput/current/lib/libvinput-preload.so
SHIM=/opt/libvirtualinput/current/lib/libvinput-udev.so
VC=/opt/libvirtualinput/current/bin/vinputctl
SDL=/tmp/sdl2_list
MAP=/tmp/gamepad-map.py
CONSUMER_ENV=(env WAYLAND_DISPLAY=wayland-0 XDG_RUNTIME_DIR=/tmp/wlhome/xdg
  LD_PRELOAD="$PRELOAD:$SHIM"
  VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny
  VINPUT_SOCKET="$SOCKET")

echo "OBSERVE_START $(date -u +%FT%TZ) label=$LABEL duration=${DURATION}s out=$OUT stopfile=$STOPFILE"
echo "NOTE: read-only; no synthetic input/restart/config change."
echo "script_pid=$$ stopfile=$STOPFILE duration=${DURATION}s" > "$OUT/monitor.info"

WPID=""; SPID=""
stop_watchers() {
  local p
  for p in "${SPID:-}" "${WPID:-}"; do
    [ -n "$p" ] && kill "$p" 2>/dev/null || true
  done
  sleep 1
  for p in "${SPID:-}" "${WPID:-}"; do
    [ -n "$p" ] && kill -9 "$p" 2>/dev/null || true
  done
  wait 2>/dev/null || true
  SPID=""; WPID=""
}
cleanup() {
  stop_watchers
  echo "CLEANUP_DONE $(date -u +%FT%TZ) watcher_leftovers=0"
  rm -f "$STOPFILE"
}
trap cleanup EXIT INT TERM

snapshot() {
  local i=$1
  "$VC" --socket "$SOCKET" list --json > "$OUT/list-$i.json" 2>&1 || true
  "$VC" --socket "$SOCKET" persist list --json > "$OUT/persist-$i.json" 2>&1 || true
  python3 - "$OUT/list-$i.json" "$OUT/persist-$i.json" "$OUT/summary-$i.txt" "$OUT/summary-persist-$i.txt" <<'PY'
import json, sys
from pathlib import Path
def summarize(path, out_path, title):
    try:
        data = json.loads(Path(path).read_text())
    except Exception as e:
        Path(out_path).write_text(f"{title}: parse error {e}\n")
        return
    lines = [f"{title} revision={data.get('revision')}"]
    for d in data.get("devices", []):
        lines.append(
            "  id={id} kind={kind} name={name} event={event} js={js} "
            "hidraw={hidraw} uniq={uniq} phys={phys} gen={gen} prod={prod} vers={vers}".format(
                id=d.get("id"), kind=d.get("kind"), name=d.get("name"),
                event=d.get("event_node"), js=d.get("js_node"),
                hidraw=d.get("hidraw_node"), uniq=d.get("uniq"),
                phys=d.get("phys"), gen=d.get("generation"),
                prod=d.get("producer"), vers=d.get("version"),
            ))
    Path(out_path).write_text("\n".join(lines) + "\n")
summarize(sys.argv[1], sys.argv[3], "DYNAMIC")
summarize(sys.argv[2], sys.argv[4], "PERSISTENT")
PY
  python3 "$MAP" "$OUT/sdl2-watch.log" "$OUT/list-$i.json" "$OUT/persist-$i.json" > "$OUT/map-$i.txt" 2>&1 || true
  tail -n +$((offset + 1)) /tmp/state/sunshine.log >> "$OUT/sunshine-new.log" 2>/dev/null || true
  offset=$(wc -l < /tmp/state/sunshine.log 2>/dev/null || echo 0)
  {
    echo "now=$(date -u +%FT%TZ) snapshot=$i"
    echo "--- ss -tnp (sunshine/48289/48290) ---"
    ss -tnp 2>/dev/null | grep -E 'sunshine|48289|48290' || true
    echo "--- ss -tnp (ESTAB) ---"
    ss -tnp 2>/dev/null | grep -E 'ESTAB' | head -200 || true
  } > "$OUT/net-$i.txt"
  {
    echo "now=$(date -u +%FT%TZ) snapshot=$i"
    echo "sys_input_events=$(ls /sys/class/input/event* 2>/dev/null | wc -l)"
    echo "sunshine_pid=$(pgrep -x sunshine | head -1) vinputd_pid=$(pgrep -x vinputd | head -1) labwc_pid=$(pgrep -x labwc | head -1) vinput_wayland_pid=$(pgrep -x vinput-wayland | head -1)"
    ps -eo pid,ppid,stat,args | grep -E "sunshine|vinputd|vinput-wayland|labwc|sdl2_list" | grep -vE "grep|ps -eo" || true
  } > "$OUT/system-$i.txt"
}

# Device add/remove/revision watcher.
timeout --kill-after=5 "$DURATION" "$VC" --socket "$SOCKET" watch > "$OUT/vinputctl-watch.log" 2>&1 &
WPID=$!
# Improved SDL2 watcher: timestamps, inst/path/GUID, add/remove/button/axis/hat/sensor.
timeout --kill-after=5 "$DURATION" "${CONSUMER_ENV[@]}" "$SDL" --watch > "$OUT/sdl2-watch.log" 2>&1 &
SPID=$!
echo "$$ $WPID $SPID" > "$OUT/pids.txt"

offset=0
i=0
last_snapshot=-10
end=$((SECONDS + DURATION))
while [ "$SECONDS" -lt "$end" ] && [ ! -e "$STOPFILE" ]; do
  now=$SECONDS
  if [ $((now - last_snapshot)) -ge 10 ]; then
    i=$((i+1))
    snapshot "$i"
    last_snapshot=$now
  fi
  sleep 1
done

# Final snapshot while the watchers are still running (map uses the SDL log).
i=$((i+1))
snapshot "$i" || true

# Stop watchers, then take a final non-watching SDL snapshot (with metadata).
stop_watchers
"${CONSUMER_ENV[@]}" timeout 5 "$SDL" > "$OUT/sdl-list-final.txt" 2>&1 || true
"$VC" --socket "$SOCKET" list --json > "$OUT/list-final.json" 2>&1 || true
"$VC" --socket "$SOCKET" persist list --json > "$OUT/persist-final.json" 2>&1 || true
python3 "$MAP" "$OUT/sdl2-watch.log" "$OUT/list-final.json" "$OUT/persist-final.json" > "$OUT/map-final.txt" 2>&1 || true
tail -n +$((offset + 1)) /tmp/state/sunshine.log >> "$OUT/sunshine-new.log" 2>/dev/null || true
{
  echo "now=$(date -u +%FT%TZ) final"
  echo "--- ss -tnp (sunshine/48289/48290) ---"
  ss -tnp 2>/dev/null | grep -E 'sunshine|48289|48290' || true
  echo "--- ss -tnp (ESTAB) ---"
  ss -tnp 2>/dev/null | grep -E 'ESTAB' | head -200 || true
} > "$OUT/net-final.txt"
{
  echo "now=$(date -u +%FT%TZ) final"
  echo "sys_input_events=$(ls /sys/class/input/event* 2>/dev/null | wc -l)"
  echo "sunshine_pid=$(pgrep -x sunshine | head -1) vinputd_pid=$(pgrep -x vinputd | head -1) labwc_pid=$(pgrep -x labwc | head -1) vinput_wayland_pid=$(pgrep -x vinput-wayland | head -1)"
  ps -eo pid,ppid,stat,args | grep -E "sunshine|vinputd|vinput-wayland|labwc|sdl2_list" | grep -vE "grep|ps -eo" || true
} > "$OUT/system-final.txt"

cleanup
WPID=""; SPID=""
echo "OBSERVE_END $(date -u +%FT%TZ) out=$OUT"
echo "Logs: vinputctl-watch.log, sdl2-watch.log, list-*.json, persist-*.json, summary-*.txt, map-*.txt, net-*.txt, system-*.txt, sunshine-new.log, sdl-list-final.txt, pids.txt, monitor.info"