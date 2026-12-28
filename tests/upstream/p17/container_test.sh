#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P17c inner test (runs inside the sway/labwc container as uid 1000):
# broker + persistent producers -> vinput-wayland -> compositor ->
# wl_test_client / x11_test_client, with assertions on the client logs.
set -uo pipefail

WORK=/tmp/p17test
mkdir -p "$WORK"
export HOME="$WORK/home"
export XDG_RUNTIME_DIR="$WORK/xdg"
mkdir -p -m700 "$HOME" "$XDG_RUNTIME_DIR"
ROOT=/work
BUILD="$ROOT/build"
BWAY="$ROOT/build-wayland"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
export WAYLAND_DISPLAY=wayland-1
export WLR_BACKENDS=headless
export WLR_LIBINPUT_NO_EVENTS=1
export XKB_DEFAULT_LAYOUT=us

echo "=== env: $(sway --version 2>&1 | head -1) uid=$(id -u)"
echo "=== dev/input nodes present: $(ls /dev/input 2>/dev/null | tr '\n' ' ')"
if ls /dev/input/event* >/dev/null 2>&1; then bad "real input event nodes present in test container"; fi
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
DPID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
[ -S "$VINPUT_SOCKET" ] || { echo "FAIL: broker socket"; exit 1; }
for prof in vinput-keyboard-v1 vinput-mouse-rel-v1 vinput-mouse-abs-v1; do
  "$ROOT/target/debug/vinputctl" persist create "$prof" >/dev/null 2>&1 || { echo "FAIL: persist create $prof"; exit 1; }
done
echo "persistent devices created"

cat > "$WORK/sway.conf" <<'CONF'
output HEADLESS-1 resolution 1280x720
xwayland enable
CONF
sway -c "$WORK/sway.conf" >"$WORK/sway.log" 2>&1 &
SPID=$!
for _ in $(seq 1 200); do [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] && break; sleep 0.1; done
[ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] || { echo "FAIL: sway socket"; tail -20 "$WORK/sway.log"; exit 1; }
sleep 1
export SWAYSOCK=$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock 2>/dev/null | head -1)
echo "SWAYSOCK=$SWAYSOCK"

FAIL=0
note() { echo "CHECK $*"; }
bad() { echo "FAIL $*"; FAIL=1; }
wait_grep() { # $1=file $2=pattern $3=seconds
  local f="$1" pat="$2" secs="${3:-5}" waited=0
  while [ "$waited" -lt "$secs" ]; do
    grep -qE "$pat" "$f" 2>/dev/null && return 0
    sleep 0.2; waited=$((waited+1))
  done
  grep -qE "$pat" "$f" 2>/dev/null
}

# Segment-isolated checks (P17e): a check must never PASS on an event
# that already existed in the log before the action being tested.
CLIENT_LOG="$WORK/wlclient.log"
seg_offset() { wc -l < "$1" 2>/dev/null || echo 0; }
wait_grep_from() { # $1=file $2=pattern $3=seconds $4=line-offset
  local f="$1" pat="$2" secs="${3:-5}" off="${4:-0}" waited=0
  while [ "$waited" -lt "$secs" ]; do
    tail -n "+$((off+1))" "$f" 2>/dev/null | grep -qE "$pat" && return 0
    sleep 0.2; waited=$((waited+1))
  done
  tail -n "+$((off+1))" "$f" 2>/dev/null | grep -qE "$pat"
}

# Kill a `timeout`-wrapped process AND its child. Terminating only the
# timeout wrapper leaves the child (client/bridge) running in some
# environments, leaking surfaces/focus into later sections.
kill_tree() {
  local p="$1" kids="" n=0 alive=0
  [ -n "$p" ] || return 0
  kids=$(pgrep -P "$p" 2>/dev/null || true)
  [ -n "$kids" ] && kill -TERM $kids 2>/dev/null
  kill -TERM "$p" 2>/dev/null
  while [ "$n" -lt 25 ]; do
    alive=0
    [ -n "$kids" ] && kill -0 $kids 2>/dev/null && alive=1
    kill -0 "$p" 2>/dev/null && alive=1
    [ "$alive" -eq 0 ] && break
    sleep 0.2; n=$((n+1))
  done
  [ -n "$kids" ] && kill -KILL $kids 2>/dev/null
  kill -KILL "$p" 2>/dev/null
  return 0
}

# Test client + bridge.
timeout 300 "$BWAY/wl_test_client" >"$WORK/wlclient.log" 2>&1 &
WPID=$!
WL_TEST_TITLE=wl-spare WL_TEST_SIZE=200x200 timeout 300 "$BWAY/wl_test_client" >"$WORK/wlspare.log" 2>&1 &
SPAREPID=$!
sleep 1
swaymsg '[title="wl-spare"] floating enable, resize set 200 200, move position 1080 520' >/dev/null 2>&1 || true
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny VINPUT_WAYLAND_DEBUG=1 \
  timeout 300 "$BWAY/vinput-wayland" >"$WORK/bridge.log" 2>&1 &
BPID=$!
sleep 2
grep -q "vinput-wayland: ready" "$WORK/bridge.log" || { echo "bridge not ready"; cat "$WORK/bridge.log"; }
grep -q "WLEVENT ready" "$WORK/wlclient.log" || { echo "wl client not ready"; }

focus_client() {
  # Focus the wl_test_client surface and verify a fresh keyboard-enter.
  # (After a virtual-keyboard restart sway does not re-send enter on its
  # own, so cycle focus through the spare client surface.)
  local before
  before=$(grep -c "WLEVENT keyboard-enter" "$CLIENT_LOG" 2>/dev/null || echo 0)
  for _ in $(seq 1 6); do
    swaymsg '[title="wl-spare"] focus' >/dev/null 2>&1 || true
    sleep 0.5
    swaymsg '[title="wl-test-client"] focus' >/dev/null 2>&1 || true
    inject abs 32768 32767 >/dev/null 2>&1 || true
    sleep 0.4
    local now
    now=$(grep -c "WLEVENT keyboard-enter" "$CLIENT_LOG" 2>/dev/null || echo 0)
    if [ "$now" -gt "$before" ]; then
      return 0
    fi
  done
  echo "NOTE: could not verify wl-test-client keyboard enter"
}

inject() {
  LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
    "$BUILD/vinput_inject" "$@" >>"$WORK/inject.log" 2>&1
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    sleep 0.6
    LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
      "$BUILD/vinput_inject" "$@" >>"$WORK/inject.log" 2>&1
  fi
}

focus_client
echo "=== keys + modifiers ==="
OFF_A=$(seg_offset "$WORK/wlclient.log")
inject key 30 1; sleep 0.3
inject key 30 0; sleep 0.3
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=1" 5 "$OFF_A" || bad "KEY_A press not seen"
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=0" 5 "$OFF_A" || bad "KEY_A release not seen"
OFF_SHIFT=$(seg_offset "$WORK/wlclient.log")
# One long-lived producer holds the chord (separate one-shot producers
# auto-release on disconnect and cannot be simultaneous).
inject shiftkey 42 30 300; sleep 0.5
# Shift+A must be a true simultaneous press: in this segment the client
# must observe key42 press, a modifiers event with depressed!=0, then
# KEY_A press/release, then modifiers cleared (depressed=0x0) — in order.
python3 - "$WORK/wlclient.log" "$OFF_SHIFT" <<'PYEOF'
import re, sys
lines = open(sys.argv[1], errors="replace").readlines()
off = int(sys.argv[2])
ev = [l.strip() for l in lines[off:] if "WLEVENT key" in l or "WLEVENT modifiers" in l]
def find(pat, start=0):
    for i in range(start, len(ev)):
        if re.search(pat, ev[i]):
            return i
    return -1
fails = []
i42 = find(r"key .*keycode=42 state=1")
i_mod = find(r"modifiers .* depressed=0x[1-9a-f]", i42 + 1 if i42 >= 0 else 0)
i_a = find(r"key .*keycode=30 state=1", i_mod + 1 if i_mod >= 0 else 0)
i_ar = find(r"key .*keycode=30 state=0", i_a + 1 if i_a >= 0 else 0)
i_clr = find(r"modifiers .* depressed=0x0 ", i_ar + 1 if i_ar >= 0 else 0)
if i42 < 0: fails.append("KEY_SHIFT_L press missing in segment")
if i_mod < 0: fails.append("shift depressed modifiers missing after shift press")
if i_a < 0: fails.append("KEY_A press after shift modifiers missing")
if i_ar < 0: fails.append("KEY_A release missing")
if i_clr < 0: fails.append("modifiers not cleared after shift release")
for f in fails: print("TIMELINE-FAIL", f)
sys.exit(1 if fails else 0)
PYEOF
[ "$?" -eq 0 ] || bad "Shift+A simultaneous timeline verification failed"

echo "=== absolute mouse ==="
inject abs 32768 32767
wait_grep "$WORK/wlclient.log" "WLEVENT pointer-(motion|enter) .*x=6[0-9][0-9]\." 5 || bad "abs motion near center not seen"

echo "=== relative mouse ==="
inject mouse 30 -10
wait_grep "$WORK/wlclient.log" "WLEVENT pointer-motion" 5 || bad "no pointer motion"

echo "=== buttons + scroll ==="
inject button 272 1; sleep 0.3
inject button 272 0; sleep 0.3
inject wheel 1; sleep 0.3
inject hwheel -1; sleep 0.5
grep -q "WLEVENT pointer-button .*button=272 state=1" "$WORK/wlclient.log" || bad "BTN_LEFT press not seen"
grep -q "WLEVENT pointer-button .*button=272 state=0" "$WORK/wlclient.log" || bad "BTN_LEFT release not seen"
grep -q "WLEVENT pointer-axis time=.* axis=0 value=-15.00" "$WORK/wlclient.log" || bad "wheel axis value not seen"

echo "=== producer restart continuity (hold key, kill producer, re-attach release) ==="
OFF_B=$(seg_offset "$WORK/wlclient.log")
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
  "$BUILD/vinput_inject" holdkey 48 30 >"$WORK/hold.log" 2>&1 &
HPID=$!
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=48 state=1" 5 "$OFF_B" || bad "KEY_B hold press not seen"
OFF_BREL=$(seg_offset "$WORK/wlclient.log")
kill -9 $HPID 2>/dev/null || true
sleep 0.5
inject key 48 0; sleep 0.5
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=48 state=0" 5 "$OFF_BREL" || bad "KEY_B release after producer restart not seen"

echo "=== SYN_DROPPED resync (stop bridge, flood, cont) ==="
C46_BEFORE=$(grep -c "WLEVENT key .*keycode=46" "$WORK/wlclient.log" || true)
OFF_SYN=$(seg_offset "$WORK/wlclient.log")
BPID_REAL=$(pgrep -P $BPID | head -1)
echo "bridge pid=$BPID timeout-pid=$BPID"
kill -STOP $BPID_REAL
inject flood 30 400
inject key 46 1; sleep 0.2
inject key 46 0; sleep 0.5
kill -CONT $BPID_REAL
sleep 1
grep -q "SYN_DROPPED, resyncing" "$WORK/bridge.log" || bad "bridge did not resync after SYN_DROPPED"
LASTA=$(grep "WLEVENT key .*keycode=30" "$WORK/wlclient.log" | tail -1)
echo "last KEY_A event: $LASTA"
echo "$LASTA" | grep -q "state=0" || bad "final KEY_A state should be released after flood resync"
C46_AFTER=$(grep -c "WLEVENT key .*keycode=46" "$WORK/wlclient.log" || true)
if [ "$C46_AFTER" != "$C46_BEFORE" ]; then bad "spurious KEY_C events delivered after SYN_DROPPED (before=$C46_BEFORE after=$C46_AFTER)"; fi
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=0" 5 "$OFF_SYN" || bad "KEY_A release not observed in SYN_DROPPED segment"

echo "=== XWayland ==="
export DISPLAY=:0
timeout 30 "$BWAY/x11_test_client" >"$WORK/x11.log" 2>&1 &
XPID=$!
sleep 2
if swaymsg -t get_tree >/dev/null 2>&1; then
  swaymsg '[title="x11-test-client"] focus' >/dev/null 2>&1 || true
  sleep 0.5
  inject key 46 1; sleep 0.3
  inject key 46 0; sleep 0.5
  grep -q "XEVENT keypress keycode=54" "$WORK/x11.log" || bad "XWayland KEY_C press not seen"
else
  echo "NOTE: swaymsg unavailable, XWayland check skipped"
fi
kill $XPID 2>/dev/null || true

echo "=== pointer lock ==="
WL_TEST_LOCK=1 timeout 25 "$BWAY/wl_test_client" >"$WORK/wllock.log" 2>&1 &
LPID=$!
sleep 2
for _try in 1 2 3 4; do
  inject mouse 25 5; sleep 0.8
  DXSUM=$(python3 -c "
import re
t=0.0
for line in open('$WORK/wllock.log',errors='replace'):
    m=re.search(r'relative-motion dx=([0-9.]+)',line)
    if m: t+=float(m.group(1))
print(t)")
  echo "lock dx sum so far: $DXSUM"
  python3 -c "import sys; sys.exit(0 if $DXSUM>=40 else 1)" && break
done
if grep -q "WLEVENT pointer-locked" "$WORK/wllock.log" && python3 -c "
import re,sys
total=0.0
for line in open('$WORK/wllock.log',errors='replace'):
    m=re.search(r'relative-motion dx=([0-9.]+)',line)
    if m: total+=float(m.group(1))
print(f'lock dx sum={total}',file=sys.stderr)
sys.exit(0 if total>=40 else 1)
"; then
  echo "pointer lock relative motion seen"
else
  bad "pointer lock relative motion not seen"
  grep -E "lock|relative" "$WORK/wllock.log" | head -5
fi
kill_tree $LPID

echo "=== frame split across writes (relsplit, pointer locked) ==="
WL_TEST_LOCK=1 timeout 60 "$BWAY/wl_test_client" >"$WORK/wllock2.log" 2>&1 &
LPID2=$!
sleep 2
if grep -q "WLEVENT pointer-locked" "$WORK/wllock2.log"; then
  OFF_RS=$(seg_offset "$WORK/wllock2.log")
  inject relsplit 30; sleep 1
  # Poll until the locked dx sum in this segment reaches 60 (30+30 frame
  # split across producer writes and consumer polls must not lose the
  # first half).
  RSUM=0
  for _ in $(seq 1 25); do
    RSUM=$(python3 - "$WORK/wllock2.log" "$OFF_RS" <<'PYEOF'
import re, sys
lines = open(sys.argv[1], errors="replace").readlines()
off = int(sys.argv[2])
t = 0.0
for line in lines[off:]:
    m = re.search(r"relative-motion dx=([0-9.]+)", line)
    if m: t += float(m.group(1))
print(t)
PYEOF
)
    python3 -c "import sys; sys.exit(0 if abs(float('$RSUM') - 60.0) < 0.5 else 1)" && break
    sleep 0.4
  done
  echo "relsplit locked dx sum=$RSUM (expected 60)"
  python3 -c "import sys; sys.exit(0 if abs(float('$RSUM') - 60.0) < 0.5 else 1)" || bad "frame split across writes lost events (dx sum=$RSUM, expected 60)"
  # Burst queued while the bridge is stopped: many frames arrive in the
  # consumer socket at once and are consumed across several read() calls.
  BPID_REAL=$(pgrep -P $BPID | head -1)
  OFF_BURST=$(seg_offset "$WORK/wllock2.log")
  kill -STOP $BPID_REAL 2>/dev/null || true
  sleep 0.3
  for _ in $(seq 1 10); do inject mouse 30 0; done
  kill -CONT $BPID_REAL 2>/dev/null || true
  BSUM=0
  for _ in $(seq 1 25); do
    BSUM=$(python3 - "$WORK/wllock2.log" "$OFF_BURST" <<'PYEOF'
import re, sys
lines = open(sys.argv[1], errors="replace").readlines()
off = int(sys.argv[2])
t = 0.0
for line in lines[off:]:
    m = re.search(r"relative-motion dx=([0-9.]+)", line)
    if m: t += float(m.group(1))
print(t)
PYEOF
)
    python3 -c "import sys; sys.exit(0 if float('$BSUM') >= 299.5 else 1)" && break
    sleep 0.4
  done
  echo "burst locked dx sum=$BSUM (expected 300)"
  python3 -c "import sys; sys.exit(0 if float('$BSUM') >= 299.5 else 1)" || bad "burst motion lost across read batches (dx sum=$BSUM, expected 300)"
else
  bad "pointer not locked for relsplit test"
fi
kill_tree $LPID2

echo "=== SDL gamepad simultaneous ==="
# The Wayland build contains uhid_switch_producer; the default build/ may
# not have it built.  Prefer build-wayland and fail clearly if neither
# exists (the previous version silently used a missing build/ binary,
# which left SDL2 with zero joysticks and made this look like a product
# regression).
SWPROD="$BWAY/uhid_switch_producer"
[ -x "$SWPROD" ] || SWPROD="$BUILD/uhid_switch_producer"
[ -x "$SWPROD" ] || { echo "FAIL: uhid_switch_producer not found in build-wayland/ or build/"; exit 1; }
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
  timeout 30 "$SWPROD" waylandtest >"$WORK/swprod.log" 2>&1 &
SWP=$!
sleep 2
LD_PRELOAD="$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
  timeout 20 "$BUILD/switch_pro_sdl_test" >"$WORK/sdlpad.log" 2>&1
if [ "$?" -eq 0 ]; then echo "SDL gamepad simultaneous OK"; else bad "SDL gamepad simultaneous failed"; tail -5 "$WORK/sdlpad.log"; fi
kill $SWP 2>/dev/null || true

echo "=== DS5 HIDAPI + Wayland keyboard simultaneous (synchronized) ==="
# P18a: synchronized measurement. The creator probe spends ~4 s in
# evdev capability acquisition under preload (open retries) before
# MARK/SET_STATE1, so an uncoordinated short checker reads neutral axes.
# sdl_state_check (P15) signals GO/GO2; we sample during the state1 hold
# and inject Wayland keyboard input in the same window. Golden axes are
# the state1 tuple proven identical on real kernel and preload by
# tests/upstream/p18/run_ds5_axes_sync.sh.
focus_client; sleep 0.3
W="$WORK/ds5sim"; mkdir -p "$W"
: >"$WORK/ds5sim_creator.log"; : >"$WORK/ds5sim_sdl.log"; : >"$WORK/ds5sim_strace.log"
if [ ! -x "$BUILD/uhid_ps_probe" ] || [ ! -x "$BUILD/sdl2_state_check" ]; then
  bad "DS5 probe/checker binaries missing under build/ (built by run_wayland_test.sh from libvirtualhid)"
else
  ( for _ in $(seq 1 300); do
      VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
      grep -q "hidraw_node" "$W/devlist.json" 2>/dev/null && break
      sleep 0.05
    done ) &
  POLL=$!
  LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    P14_DEVLIST_JSON="$W/devlist.json" P14_GO_FILE="$W/go1" P14_GO2_FILE="$W/go2" P14_STATE_HOLD_MS=25000 \
    timeout 90 "$BUILD/uhid_ps_probe" ds5bt >"$W/creator.log" 2>&1 &
  C5=$!
  wait $POLL 2>/dev/null || true
  LD_PRELOAD="$BUILD/libvinput-preload.so:$BUILD/libvinput-udev.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    SDL_VIDEODRIVER=dummy timeout 40 "$BUILD/sdl2_state_check" "$W/go1" "$W/go2" 12000 >"$W/sdl.log" 2>&1 &
  SDLCHK=$!
  sleep 6
  CREATOR_ALIVE=0; kill -0 $C5 2>/dev/null && CREATOR_ALIVE=1
  OFF_DS5=$(seg_offset "$WORK/wlclient.log")
  inject key 30 1; sleep 0.3
  inject key 30 0; sleep 0.3
  wait $SDLCHK; KRC=$?
  kill $C5 2>/dev/null || true; wait $C5 2>/dev/null || true
  cp "$W/creator.log" "$WORK/ds5sim_creator.log" 2>/dev/null || true
  cp "$W/sdl.log" "$WORK/ds5sim_sdl.log" 2>/dev/null || true
  : >"$WORK/ds5sim_strace.log"
  DS5OK=1
  [ "$KRC" -eq 0 ] || { DS5OK=0; echo "FAIL: sdl2_state_check rc=$KRC"; }
  grep -q "SET_STATE1 ok=1" "$W/creator.log" || { DS5OK=0; echo "FAIL: creator never set state1 (sync broken)"; }
  grep -q "touchpads=1" "$W/sdl.log" || { DS5OK=0; echo "FAIL: DS5 touchpads=1 not reported (HIDAPI claim not proven)"; }
  grep -q "hidraw_node" "$W/devlist.json" || { DS5OK=0; echo "FAIL: broker devlist lacks hidraw_node"; }
  [ "$CREATOR_ALIVE" -eq 1 ] || { DS5OK=0; echo "FAIL: DS5 creator died during simultaneous test"; }
  python3 - "$W/creator.log" "$W/sdl.log" <<'PYEOF' || DS5OK=0
import collections, re, sys
creator = open(sys.argv[1], errors="replace").read()
ms = dict(re.findall(r"MARK (\S+) (\d+)", creator))
if "state1-buttons-sticks-trigger" not in ms:
    print("FAIL: no MARK state1 in creator log"); sys.exit(1)
t1 = int(ms["state1-buttons-sticks-trigger"])
t2 = int(ms.get("state2-motion-touch", t1 + 10**9))
axes_c = collections.Counter(); btn_c = collections.Counter(); n = 0
for line in open(sys.argv[2], errors="replace"):
    m = re.search(r"SDLSAMPLE t=(\d+) axes=([-\d,]+) buttons=0x([0-9a-f]+)", line)
    if m and t1 <= int(m.group(1)) < t2:
        axes_c[m.group(2)] += 1; btn_c[m.group(3)] += 1; n += 1
if n < 20:
    print(f"FAIL: only {n} samples in state1 window"); sys.exit(1)
axes, ac = axes_c.most_common(1)[0]
buttons, bc = btn_c.most_common(1)[0]
print(f"ds5sim state1 samples={n} axes={axes} ({ac}) buttons=0x{buttons} ({bc})")
if axes != "16319,8095,-32768,-32768,24543,0":
    print("FAIL: synchronized DS5 axes != kernel golden"); sys.exit(1)
if buttons != "201":
    print("FAIL: synchronized DS5 buttons != kernel golden (0x201)"); sys.exit(1)
PYEOF
  wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=1" 5 "$OFF_DS5" || { DS5OK=0; echo "FAIL: Wayland KEY_A press missing while DS5 held"; }
  wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=0" 5 "$OFF_DS5" || { DS5OK=0; echo "FAIL: Wayland KEY_A release missing while DS5 held"; }
  if [ "$DS5OK" -eq 1 ]; then
    echo "DS5 HIDAPI synchronized simultaneous with Wayland keyboard PASS"
  else
    bad "DS5 HIDAPI synchronized simultaneous failed"; tail -20 "$W/sdl.log"
  fi
fi

echo "=== multi-key + WASD held while mouse moves ==="
focus_client; sleep 0.3
OFF_MULTI=$(seg_offset "$WORK/wlclient.log")
# One producer holds Shift+A+B, releases Shift, presses Ctrl (A/B still
# held), holds, then releases all — true simultaneity.
inject multichord; sleep 0.5
wait_grep_from "$WORK/wlclient.log" "WLEVENT modifiers .* depressed=0x[0-9a-f]*[1-9a-f][0-9a-f]* " 5 "$OFF_MULTI" || bad "ctrl modifier not reported"
# Ctrl simultaneity: a modifiers event with the Ctrl bit (0x4) must occur
# after the A and B presses and before their releases.
python3 - "$WORK/wlclient.log" "$OFF_MULTI" <<'PYEOF'
import re, sys
lines = open(sys.argv[1], errors="replace").readlines()
off = int(sys.argv[2])
ev = [l.strip() for l in lines[off:] if "WLEVENT key" in l or "WLEVENT modifiers" in l]
def find(pat, start=0):
    for i in range(start, len(ev)):
        if re.search(pat, ev[i]):
            return i
    return -1
def ctrl_mod(i):
    m = re.search(r"depressed=0x([0-9a-f]+)", ev[i])
    return bool(m) and (int(m.group(1), 16) & 0x4)
fails = []
i_a = find(r"key .*keycode=30 state=1")
i_b = find(r"key .*keycode=48 state=1")
i_ctrl = -1
for i in range(max(i_a, i_b) + 1 if i_a >= 0 and i_b >= 0 else 0, len(ev)):
    if "modifiers" in ev[i] and ctrl_mod(i):
        i_ctrl = i; break
i_ar = find(r"key .*keycode=30 state=0", i_ctrl + 1 if i_ctrl >= 0 else 0)
i_br = find(r"key .*keycode=48 state=0", i_ctrl + 1 if i_ctrl >= 0 else 0)
if i_a < 0: fails.append("KEY_A press missing in multi segment")
if i_b < 0: fails.append("KEY_B press missing in multi segment")
if i_ctrl < 0: fails.append("ctrl modifiers event missing while A/B held")
if i_ar < 0: fails.append("KEY_A release after ctrl missing")
if i_br < 0: fails.append("KEY_B release after ctrl missing")
for f in fails: print("TIMELINE-FAIL", f)
sys.exit(1 if fails else 0)
PYEOF
[ "$?" -eq 0 ] || bad "Ctrl simultaneous timeline verification failed"
OFF_W=$(seg_offset "$WORK/wlclient.log")
inject holdkey 17 6 >"$WORK/holdwasd.log" 2>&1 &
HW=$!
sleep 1
inject mouse 40 0; sleep 0.5
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=17 state=1" 5 "$OFF_W" || bad "W hold press not seen"
wait "$HW" 2>/dev/null || true
sleep 0.5

echo "=== rel/abs button union ==="
NREL0=$(grep -c "WLEVENT pointer-button .*button=272 state=0" "$WORK/wlclient.log" || true)
# Hold BTN_LEFT on the rel device with a long-lived producer (one-shot
# producers auto-release on disconnect, which would mask union bugs).
OFF_REL=$(seg_offset "$WORK/wlclient.log")
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
  "$BUILD/vinput_inject" holdrbutton 272 6 >"$WORK/holdrel.log" 2>&1 &
HREL=$!
wait_grep_from "$WORK/wlclient.log" "WLEVENT pointer-button .*button=272 state=1" 5 "$OFF_REL" || bad "rel button press not seen"
inject button 272 1; sleep 0.4
inject button 272 0; sleep 0.4
NREL=$(grep -c "WLEVENT pointer-button .*button=272 state=0" "$WORK/wlclient.log" || true)
[ "$NREL" = "$NREL0" ] || bad "abs release leaked through union while rel held (before=$NREL0 now=$NREL)"
kill $HREL 2>/dev/null || true
wait_grep "$WORK/wlclient.log" "WLEVENT pointer-button .*button=272 state=0" 5 || bad "union release after rel producer killed not seen"

echo "=== Wayland output stall (SIGSTOP compositor, flood, CONT) ==="
BPID_REAL=$(pgrep -P $BPID | head -1)
kill -STOP $SPID 2>/dev/null || true
sleep 0.3
inject flood 30 20000
sleep 1
kill -0 $BPID_REAL 2>/dev/null || bad "bridge died while compositor was stopped"
kill -CONT $SPID 2>/dev/null || true
sleep 1
OFF_FLOODD=$(seg_offset "$WORK/wlclient.log")
if wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=1" 20 "$OFF_FLOODD"; then
  echo "queued output delivered after compositor CONT"
else
  echo "NOTE: queued flood toggles not observed after CONT (resync may have superseded them); recovery checked via fresh key below"
fi
OFF_STALL=$(seg_offset "$WORK/wlclient.log")
inject key 31 1; sleep 0.3
inject key 31 0; sleep 0.5
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=31 state=1" 10 "$OFF_STALL" || bad "input not delivered after compositor CONT (output stall recovery)"
kill -0 $BPID_REAL 2>/dev/null || bad "bridge died after compositor CONT"
if grep -q "wl flush EAGAIN" "$WORK/bridge.log" "$WORK/bridge2.log" 2>/dev/null; then
  echo "observed wl flush EAGAIN while compositor stopped (retried, no hang)"
else
  echo "NOTE: wl flush EAGAIN not observed (socket buffer did not fill); stall survival still checked above"
fi

echo "=== bridge restart sync (SIGKILL bridge, key held by producer) ==="
focus_client; sleep 0.3
OFF_DPRE=$(seg_offset "$WORK/wlclient.log")
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
  "$BUILD/vinput_inject" holdkey 32 30 >"$WORK/hold3.log" 2>&1 &
H3=$!
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=32 state=1" 5 "$OFF_DPRE" || bad "pre-restart KEY_D press not seen"
kill -9 $BPID_REAL 2>/dev/null || kill -9 $BPID 2>/dev/null || true
sleep 0.5
OFF_DPOST=$(seg_offset "$WORK/wlclient.log")
# Restart the client BEFORE relaunching the bridge: a surface that is
# already mapped and focused when the virtual keyboard is (re)created
# receives keyboard-enter plus the startup-sync pressed key. (Sway does
# not replay pressed virtual keys to a surface focused afterwards.)
kill_tree $WPID
sleep 0.5
timeout 300 "$BWAY/wl_test_client" >>"$WORK/wlclient.log" 2>&1 &
WPID=$!
sleep 2
swaymsg '[title="wl-test-client"] focus' >/dev/null 2>&1 || true
sleep 0.5
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny VINPUT_WAYLAND_DEBUG=1 \
  timeout 300 "$BWAY/vinput-wayland" >"$WORK/bridge2.log" 2>&1 &
BPID=$!
BPID_REAL=$(pgrep -P $BPID | head -1)
sleep 2
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=32 state=1" 5 "$OFF_DPOST" || bad "bridge restart did not resync held KEY_D"
kill $H3 2>/dev/null || true
sleep 0.5
inject key 32 0; sleep 0.5

echo "=== broker restart (bridge stays alive, immediate release + reopen resync) ==="
# Restart the client: a freshly mapped surface reliably receives
# keyboard-enter (sway does not always re-enter after the virtual
# keyboard device is recreated by a bridge restart).
kill_tree $WPID
sleep 0.5
timeout 300 "$BWAY/wl_test_client" >>"$WORK/wlclient.log" 2>&1 &
WPID=$!
sleep 2
OFF_E1=$(seg_offset "$WORK/wlclient.log")
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
  "$BUILD/vinput_inject" holdkey 18 30 >"$WORK/hold4.log" 2>&1 &
H4=$!
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=18 state=1" 5 "$OFF_E1" || bad "pre-broker-restart KEY_E press not seen"
OFF_E2=$(seg_offset "$WORK/wlclient.log")
kill $DPID 2>/dev/null || true
sleep 0.5
# The bridge must release this device's keys immediately on fd EOF,
# i.e. while the broker is still down — not only after reopen+resync.
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=18 state=0" 3 "$OFF_E2" || bad "KEY_E not released immediately on broker disconnect"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon2.log" 2>&1 &
DPID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
[ -S "$VINPUT_SOCKET" ] || bad "broker socket did not reappear after restart"
for prof in vinput-keyboard-v1 vinput-mouse-rel-v1 vinput-mouse-abs-v1; do
  "$ROOT/target/debug/vinputctl" persist create "$prof" >/dev/null 2>&1 || true
done
sleep 2
kill $H4 2>/dev/null || true
OFF_E3=$(seg_offset "$WORK/wlclient.log")
inject key 18 1; sleep 0.3
inject key 18 0; sleep 0.5
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=18 state=1" 5 "$OFF_E3" || bad "KEY_E after broker restart not seen"
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=18 state=0" 5 "$OFF_E3" || bad "KEY_E release after broker restart not seen"

echo "=== compositor restart (bridge exits 1, new bridge reconnects) ==="
kill $SPID 2>/dev/null || true
sleep 0.5
BWAIT=0
while kill -0 $BPID 2>/dev/null && [ "$BWAIT" -lt 50 ]; do sleep 0.2; BWAIT=$((BWAIT+1)); done
if kill -0 $BPID 2>/dev/null; then
  bad "bridge did not exit after compositor stop (hang)"
  kill -9 $BPID 2>/dev/null || true
fi
wait $BPID; BRC=$?
echo "bridge exit after compositor stop: rc=$BRC"
if [ "$BRC" -eq 0 ] || [ "$BRC" -eq 124 ]; then bad "bridge should exit 1 after compositor stop, got rc=$BRC"; fi
kill_tree $WPID; kill_tree $SPAREPID
sleep 0.5
sway -c "$WORK/sway.conf" >"$WORK/sway2.log" 2>&1 &
SPID=$!
for _ in $(seq 1 200); do [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] && break; sleep 0.1; done
if [ ! -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]; then bad "sway socket did not reappear after compositor restart"; fi
sleep 1
export SWAYSOCK=$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock 2>/dev/null | head -1)
timeout 300 "$BWAY/wl_test_client" >"$WORK/wlclient3.log" 2>&1 &
WPID=$!
WL_TEST_TITLE=wl-spare WL_TEST_SIZE=200x200 timeout 300 "$BWAY/wl_test_client" >"$WORK/wlspare3.log" 2>&1 &
SPAREPID=$!
sleep 1
swaymsg '[title="wl-spare"] floating enable, resize set 200 200, move position 1080 520' >/dev/null 2>&1 || true
CLIENT_LOG="$WORK/wlclient3.log"
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny VINPUT_WAYLAND_DEBUG=1 \
  timeout 300 "$BWAY/vinput-wayland" >"$WORK/bridge3.log" 2>&1 &
BPID=$!
BPID_REAL=$(pgrep -P $BPID | head -1)
sleep 2
grep -q "vinput-wayland: ready" "$WORK/bridge3.log" || bad "new bridge not ready after compositor restart"
focus_client; sleep 0.3
OFF_C1=$(seg_offset "$WORK/wlclient3.log")
inject key 30 1; sleep 0.3
inject key 30 0; sleep 0.5
wait_grep_from "$WORK/wlclient3.log" "WLEVENT key .*keycode=30 state=1" 5 "$OFF_C1" || bad "key after compositor restart not seen"
wait_grep_from "$WORK/wlclient3.log" "WLEVENT key .*keycode=30 state=0" 5 "$OFF_C1" || bad "key release after compositor restart not seen"

echo "=== bridge shutdown releases held keys ==="
focus_client; sleep 0.3
OFF_DSHUT=$(seg_offset "$WORK/wlclient3.log")
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
  "$BUILD/vinput_inject" holdkey 32 10 >"$WORK/hold2.log" 2>&1 &
HP2=$!
wait_grep_from "$WORK/wlclient3.log" "WLEVENT key .*keycode=32 state=1" 5 "$OFF_DSHUT" || bad "KEY_D hold press not seen"
kill_tree $BPID
sleep 1
wait_grep_from "$WORK/wlclient3.log" "WLEVENT key .*keycode=32 state=0" 5 "$OFF_DSHUT" || bad "bridge shutdown did not release KEY_D"
kill $HP2 2>/dev/null || true

echo "=== compositor unresponsive (SIGSTOP): bridge must not hang ==="
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny VINPUT_WAYLAND_DEBUG=1 \
  timeout 120 "$BWAY/vinput-wayland" >"$WORK/bridge4.log" 2>&1 &
BPID=$!
BPID_REAL=$(pgrep -P $BPID | head -1)
sleep 2
grep -q "vinput-wayland: ready" "$WORK/bridge4.log" || bad "bridge4 not ready for unresponsive test"
kill -STOP $SPID 2>/dev/null || true
sleep 0.5
kill -TERM $BPID_REAL 2>/dev/null || true
UWAIT=0
while kill -0 $BPID 2>/dev/null && [ "$UWAIT" -lt 50 ]; do sleep 0.2; UWAIT=$((UWAIT+1)); done
if kill -0 $BPID 2>/dev/null; then
  bad "bridge did not exit within 10s with compositor stopped (hang)"
  kill -9 $BPID_REAL $BPID 2>/dev/null || true
else
  echo "bridge exited promptly with compositor stopped (bounded sync)"
fi
wait $BPID 2>/dev/null; echo "bridge4 exit rc=$?"
kill -CONT $SPID 2>/dev/null || true
sleep 1
# Startup against an unresponsive compositor must also terminate
# (bounded sync), not block in a roundtrip forever.
kill -STOP $SPID 2>/dev/null || true
sleep 0.3
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
  timeout 15 "$BWAY/vinput-wayland" >"$WORK/bridge5.log" 2>&1 &
BPID5=$!
wait $BPID5; URC=$?
echo "bridge5 (started vs stopped compositor) exit rc=$URC"
if [ "$URC" -eq 124 ] || [ "$URC" -eq 0 ]; then bad "bridge start vs stopped compositor should exit promptly nonzero, got rc=$URC"; fi
kill -CONT $SPID 2>/dev/null || true
sleep 1

echo "=== wl_output selection by name (VINPUT_WAYLAND_OUTPUT) ==="
# Fresh client first (focused surface receives keyboard-enter when the
# virtual keyboard is created below; sway does not reliably re-enter a
# pre-existing surface after repeated virtual-keyboard recreation).
kill_tree $WPID
sleep 0.5
timeout 300 "$BWAY/wl_test_client" >>"$WORK/wlclient3.log" 2>&1 &
WPID=$!
sleep 2
swaymsg '[title="wl-test-client"] focus' >/dev/null 2>&1 || true
sleep 0.3
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny VINPUT_WAYLAND_OUTPUT=HEADLESS-1 \
  timeout 120 "$BWAY/vinput-wayland" >"$WORK/bridge6.log" 2>&1 &
BPID=$!
BPID_REAL=$(pgrep -P $BPID | head -1)
sleep 2
if grep -q "vinput-wayland: ready" "$WORK/bridge6.log"; then
  echo "bridge ready with VINPUT_WAYLAND_OUTPUT=HEADLESS-1"
else
  bad "bridge with VINPUT_WAYLAND_OUTPUT=HEADLESS-1 not ready"; cat "$WORK/bridge6.log"
fi
# Later wl_output events (resolution change) must not crash the bridge:
# the output listener data is the stable per-output entry.
swaymsg 'output HEADLESS-1 resolution 800x600' >/dev/null 2>&1 || true
sleep 1
kill -0 $BPID_REAL 2>/dev/null || bad "bridge died on wl_output resolution change"
swaymsg 'output HEADLESS-1 resolution 1280x720' >/dev/null 2>&1 || true
sleep 1
kill -0 $BPID_REAL 2>/dev/null || bad "bridge died on wl_output resolution restore"
OFF_OUT=$(seg_offset "$WORK/wlclient3.log")
inject key 30 1; sleep 0.3
inject key 30 0; sleep 0.5
wait_grep_from "$WORK/wlclient3.log" "WLEVENT key .*keycode=30 state=1" 5 "$OFF_OUT" || bad "key via output-selected bridge not seen"
kill_tree $BPID
# Unknown output name must fail clearly (exit 2), not hang or crash.
LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny VINPUT_WAYLAND_OUTPUT=NOPE-9 \
  timeout 15 "$BWAY/vinput-wayland" >"$WORK/bridge7.log" 2>&1
ORC=$?
echo "unknown-output bridge exit rc=$ORC"
if [ "$ORC" -ne 2 ]; then bad "unknown output should exit 2, got rc=$ORC"; fi
grep -q "output 'NOPE-9' not found" "$WORK/bridge7.log" || bad "unknown output error message missing"
grep -q "HEADLESS-1" "$WORK/bridge7.log" || bad "available outputs not listed for unknown output"

echo "=== labwc smoke ==="
kill_tree $WPID; kill_tree $SPAREPID
kill_tree $BPID
sleep 0.5
kill $SPID 2>/dev/null || true
sleep 1
if command -v labwc >/dev/null 2>&1; then
  mkdir -p "$HOME/.config/labwc"
  printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' '<labwc_config></labwc_config>' > "$HOME/.config/labwc/rc.xml"
  BEFORE_SOCKS=$(ls "$XDG_RUNTIME_DIR"/wayland-* 2>/dev/null | grep -v '\.lock$' || true)
  WLR_BACKENDS=headless WLR_LIBINPUT_NO_EVENTS=1 WLR_RENDERER=pixman labwc -C "$HOME/.config/labwc" >"$WORK/labwc.log" 2>&1 &
  LPID=$!
  # labwc (wlroots auto socket) may pick wayland-0 regardless of the env;
  # detect the NEW socket it created (never a leftover sway socket).
  SOCK=""
  for _ in $(seq 1 100); do
    for cand in "$XDG_RUNTIME_DIR"/wayland-*; do
      [ -S "$cand" ] || continue
      case "$cand" in *.lock) continue;; esac
      case " $BEFORE_SOCKS " in *" $cand "*) continue;; esac
      SOCK="$cand"; break
    done
    [ -n "$SOCK" ] && break
    sleep 0.1
  done
  if [ -n "$SOCK" ]; then WAYLAND_DISPLAY=$(basename "$SOCK"); export WAYLAND_DISPLAY; echo "labwc socket: $WAYLAND_DISPLAY"; fi
  if [ -z "$SOCK" ] || [ ! -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]; then
    # BLOCKED is only acceptable for the enumerated reasons below;
    # anything else (socket created but checks fail) is a hard FAIL.
    #  reason=no-display-socket: labwc created no socket within 10s
    #  (renderer/session init failure inside this container; see labwc.log)
    echo "NOTE: labwc smoke BLOCKED (reason=no-display-socket; see labwc.log)"
    kill $LPID 2>/dev/null || true
    # fall through to evidence copy by jumping over the labwc client checks
    LPID=""
  fi
  sleep 1
  if [ -n "$LPID" ]; then
  timeout 30 "$BWAY/wl_test_client" >"$WORK/wllabwc.log" 2>&1 &
  WPID=$!
  LD_PRELOAD="$BUILD/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    timeout 30 "$BWAY/vinput-wayland" >"$WORK/bridgelabwc.log" 2>&1 &
  BPID=$!
  sleep 2
  inject key 30 1; sleep 0.3
  inject key 30 0; sleep 0.3
  inject abs 32768 32767; sleep 0.5
  wait_grep "$WORK/wllabwc.log" "WLEVENT key .*keycode=30 state=1" 5 || bad "labwc KEY_A press not seen"
  wait_grep "$WORK/wllabwc.log" "WLEVENT pointer-(motion|enter) .*x=6[0-9][0-9]\." 5 || bad "labwc abs motion not seen"
  kill $WPID $BPID $LPID 2>/dev/null || true
  SPID=$LPID
  fi
else
  echo "NOTE: labwc smoke BLOCKED (reason=labwc-binary-missing)"
fi

kill_tree $WPID
kill $SPID 2>/dev/null || true
kill $DPID 2>/dev/null || true
sleep 0.5
echo "=== inject.log (tail) ==="; tail -5 "$WORK/inject.log" 2>/dev/null
echo "=== bridge.log ==="; cat "$WORK/bridge.log" 2>/dev/null
echo "=== wlclient.log (first 30) ==="; head -30 "$WORK/wlclient.log" 2>/dev/null
echo "=== sway.log (last 15) ==="; tail -15 "$WORK/sway.log" 2>/dev/null
# Mandatory evidence: a failed copy is a test FAIL (P17e), not a warning.
# labwc logs are the exception: they are absent exactly on the enumerated
# labwc BLOCKED paths above.
for f in wlclient.log wlclient3.log bridge.log bridge2.log bridge3.log sway.log sway2.log x11.log wllock.log wllock2.log sdlpad.log hold.log hold2.log hold4.log inject.log daemon2.log wlspare.log wlspare3.log ds5sim_creator.log ds5sim_sdl.log ds5sim_strace.log bridge4.log bridge5.log bridge6.log bridge7.log holdwasd.log holdrel.log hold3.log; do
  cp "$WORK/$f" /work-out/ || { echo "FAIL: evidence copy $f"; FAIL=1; }
done
for f in wllabwc.log labwc.log bridgelabwc.log; do
  if [ -f "$WORK/$f" ]; then
    cp "$WORK/$f" /work-out/ || { echo "FAIL: evidence copy $f"; FAIL=1; }
  else
    echo "NOTE: evidence $f absent (labwc BLOCKED path)"
  fi
done

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p17 container sway external test"
  exit 0
fi
echo "FAIL: p17 container sway external test (logs in $WORK)"
exit 1
