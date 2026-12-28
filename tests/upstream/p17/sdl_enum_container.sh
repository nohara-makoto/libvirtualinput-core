#!/bin/bash
# SDL2/SDL3 gamepad enumeration regression cases (test-only).
# Runs inside the p17 test image as uid 1000 with /dev/uhid and /dev/uinput
# passed by the runner.  The product runtime remains non-privileged.
set -u
WORK=/tmp/sdlenum
OUT=/out
mkdir -p "$WORK/run" "$OUT"
export HOME="$WORK/home"
export XDG_RUNTIME_DIR="$WORK/run"
mkdir -p -m 700 "$HOME" "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
PRELOAD="/work/build/libvinput-preload.so"
SHIM="$PRELOAD:/work/build/libvinput-udev.so"
CONSUMER="VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny VINPUT_SOCKET=$VINPUT_SOCKET"
PASS=0; FAIL=0
ok() { echo "PASS $*"; PASS=$((PASS+1)); }
bad() { echo "FAIL $*"; FAIL=$((FAIL+1)); }
wait_socket() {
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && return 0; sleep 0.05; done
  return 1
}
start_switch() {
  env LD_PRELOAD="$PRELOAD" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
    /work/build-wayland/uhid_switch_producer waylandtest >"$WORK/switch.log" 2>&1 &
  SWP=$!
}
start_ds5() {
  D="$WORK/ds5"; mkdir -p "$D"
  ( for _ in $(seq 1 300); do
      VINPUT_SOCKET="$VINPUT_SOCKET" /work/target/debug/vinputctl list --json >"$D/devlist.json" 2>/dev/null || true
      grep -q "hidraw_node" "$D/devlist.json" 2>/dev/null && break
      sleep 0.05
    done ) &
  local POLL=$!
  env LD_PRELOAD="$PRELOAD" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
    P14_DEVLIST_JSON="$D/devlist.json" P14_GO_FILE="$D/go1" P14_GO2_FILE="$D/go2" P14_STATE_HOLD_MS=25000 \
    timeout 90 /work/build/uhid_ps_probe ds5bt >"$D/creator.log" 2>&1 &
  DS5=$!
  wait "$POLL" 2>/dev/null || true
}
stop_producers() {
  [ -n "${SWP:-}" ] && kill -9 "$SWP" 2>/dev/null || true
  [ -n "${DS5:-}" ] && kill -9 "$DS5" 2>/dev/null || true
  SWP=""; DS5=""
  sleep 1
}

enum_run() { # label expect_rc args...
  local label="$1" want="$2"; shift 2
  env LD_PRELOAD="$SHIM" $CONSUMER /work/build/sdl_enum_test "$@" >"$OUT/$label.log" 2>&1
  local rc=$?
  if [ "$rc" = "$want" ]; then ok "$label (rc=$rc)"; else bad "$label (rc=$rc want=$want)"; fi
  cat "$OUT/$label.log"
}
enum_any() { enum_run "$1" 0 "${@:2}"; }

/work/target/debug/vinputd --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
DPID=$!
wait_socket || { bad "broker socket"; cat "$WORK/daemon.log"; exit 1; }
for prof in vinput-keyboard-v1 vinput-mouse-rel-v1 vinput-mouse-abs-v1; do
  /work/target/debug/vinputctl persist create "$prof" >/dev/null 2>&1 || true
done

# 1: SDL init before any pad exists.
if env LD_PRELOAD="$SHIM" $CONSUMER /work/build/sdl_enum_test >"$OUT/no_pad.log" 2>&1; then
  bad "no-pad unexpectedly found a gamepad"
else
  ok "no-pad: SDL init before pad sees 0 (rc=2)"
  grep -q 'count=0' "$OUT/no_pad.log" && ok "no-pad count=0" || bad "no-pad count != 0"
fi

# 2: Switch Pro exists before SDL init; HIDAPI on/off and preload-only.
start_switch
sleep 4
enum_any switch_hidapi1
grep -q 'Switch Pro' "$OUT/switch_hidapi1.log" && ok "switch name visible" || bad "switch name missing"
enum_any switch_hidapi0 hidapi0
enum_any switch_preload_only hidapi1
# Re-run the preload-only variant with the udev shim removed explicitly.
env LD_PRELOAD="$PRELOAD" $CONSUMER /work/build/sdl_enum_test retry 5 >"$OUT/switch_preload_only.log" 2>&1 && \
  ok "switch preload-only retry sees pad" || bad "switch preload-only retry"
grep -q 'Switch Pro' "$OUT/switch_preload_only.log" && ok "preload-only name" || bad "preload-only name missing"
stop_producers

# 3: SDL process starts before the pad, pad appears later (hotplug after init).
env LD_PRELOAD="$SHIM" $CONSUMER /work/build/sdl_enum_test watch 12 >"$OUT/before_after.log" 2>&1 &
WATCH=$!
sleep 2
start_switch
sleep 6
wait $WATCH 2>/dev/null || true
if grep -q 'count=0' "$OUT/before_after.log" && grep -q 'count=1' "$OUT/before_after.log"; then
  ok "SDL-before-pad then connect: 0 -> 1 observed"
else
  bad "SDL-before-pad transition not observed"
fi
stop_producers

# 4: Hotplug/disconnect/reconnect with a watching SDL2 process.
start_switch
sleep 4
env LD_PRELOAD="$SHIM" $CONSUMER /work/build/sdl_enum_test watch 25 >"$OUT/hotplug.log" 2>&1 &
WATCH=$!
sleep 3
kill $SWP 2>/dev/null; wait $SWP 2>/dev/null || true
sleep 3
start_switch
sleep 8
wait $WATCH 2>/dev/null || true
if grep -q 'count=1' "$OUT/hotplug.log" && grep -q 'count=0' "$OUT/hotplug.log"; then
  ok "hotplug disconnect/reconnect: 1 -> 0 -> 1 observed"
else
  bad "hotplug transition not observed (SDL2 may not re-enumerate)"
fi
stop_producers

# 5: DS5 alone (p17 DS5 producer setup).
start_ds5
sleep 2
if env LD_PRELOAD="$SHIM" $CONSUMER /work/build/sdl_enum_test retry 20 >"$OUT/ds5_retry.log" 2>&1; then
  ok "DS5 alone: SDL2 sees a gamepad"
else
  bad "DS5 alone: SDL2 did not see a gamepad"
fi
grep -qiE 'PlayStation|DualShock|DualSense|DS4|DS5' "$OUT/ds5_retry.log" && ok "DS5 name visible" || bad "DS5 name not visible"
kill $DS5 2>/dev/null; wait $DS5 2>/dev/null || true
sleep 1

# 6: Switch Pro + DS5 simultaneously.
start_switch
start_ds5
seen=0
for _ in $(seq 1 20); do
  if env LD_PRELOAD="$SHIM" $CONSUMER /work/build/sdl_enum_test expect 2 >"$OUT/multiple.log" 2>&1; then seen=1; break; fi
  sleep 1
done
if [ "$seen" = 1 ]; then
  ok "multiple pads: SDL2 sees 2+"
  grep -q 'Switch Pro' "$OUT/multiple.log" && ok "multiple: Switch Pro name" || bad "multiple: Switch Pro name missing"
  grep -qiE 'PlayStation|DualShock|DualSense|DS4|DS5' "$OUT/multiple.log" && ok "multiple: DS5 name" || bad "multiple: DS5 name missing"
else
  bad "multiple pads: SDL2 did not see 2+"
fi
stop_producers
sleep 1

# 7: SDL3 with Switch Pro (if the image has SDL3; the p17test Dockerfile adds it).
start_switch
sleep 4
if [ -x /work/build-wayland/switch_pro_sdl3_test ]; then
  if env LD_PRELOAD="$SHIM" $CONSUMER SDL_VIDEODRIVER=dummy timeout 30 \
      /work/build-wayland/switch_pro_sdl3_test >"$OUT/sdl3.log" 2>&1; then
    ok "SDL3 Switch Pro state/FF/motion"
  else
    bad "SDL3 Switch Pro test failed"
  fi
  tail -5 "$OUT/sdl3.log"
else
  echo "NOTE: switch_pro_sdl3_test binary not present; SDL3 case skipped"
fi
stop_producers

echo "SDL_ENUM SUMMARY: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
