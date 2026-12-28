#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P14 PlayStation (DualSense/DualShock4) preload integration check.
#
# Uses the Sunshine candidate test binary (built by the P13c run.sh trees,
# override with SUNSHINE_TEST_BIN) whose P13c harness allocates a virtual
# gamepad through the real libvirtualhid UHID backend under
# libvinput-preload, while ff_producer drives evdev FF_RUMBLE. This
# exercises: vinputd PlayStation profile creation (3 evdev nodes),
# input-report parsing (via libvirtualhid periodic reports) and FF
# output encoding back to the UHID session.
#
# Prerequisites: libvirtualinput built (target/debug/vinputd,
# build/libvinput-preload.so) and a Sunshine test binary built from the
# P13c candidate tree (see tests/upstream/p13c/run.sh).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
BIN="${SUNSHINE_TEST_BIN:-/tmp/opencode/p13b/sunshine/build/tests/test_sunshine}"
OUT="${P14_OUT:-$SCRIPT_DIR/results}"
mkdir -p "$OUT"
WORK="$(mktemp -d /tmp/opencode/p14_run.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
[ -d "$WORK" ] || { echo "FAIL: work dir $WORK was not created"; exit 1; }
mkdir -p "$WORK/scenarios"
# Record the Sunshine test binary provenance (hash + source HEAD when the
# binary lives in a git tree, as in the P13c candidate tree).
if [ -x "$BIN" ]; then
  sha256sum "$BIN" | awk '{print $1"  "$2}' > "$OUT/sunshine_test_binary_sha256.txt"
  BIN_DIR="$(dirname "$BIN")"
  while [ "$BIN_DIR" != "/" ]; do
    if [ -d "$BIN_DIR/.git" ]; then
      echo "sunshine_src_head=$(git -C "$BIN_DIR" rev-parse HEAD 2>/dev/null)" > "$OUT/sunshine_test_binary_source.txt"
      git -C "$BIN_DIR" status --porcelain -- src/platform/virtualhid_input.cpp src/stream.cpp >> "$OUT/sunshine_test_binary_source.txt" 2>/dev/null || true
      break
    fi
    BIN_DIR="$(dirname "$BIN_DIR")"
  done
fi

[ -x "$ROOT/target/debug/vinputd" ] || { echo "FAIL: build libvirtualinput first (vinputd missing)"; exit 1; }
[ -f "$BUILD/libvinput-preload.so" ] || { echo "FAIL: libvinput-preload.so missing in $BUILD"; exit 1; }
[ -x "$BIN" ] || { echo "FAIL: Sunshine test binary missing at $BIN (build via tests/upstream/p13c/run.sh or set SUNSHINE_TEST_BIN)"; exit 1; }

gcc -O2 -Wall -Wextra -o "$WORK/ff_producer" "$ROOT/tests/upstream/p13c/ff_producer.c" \
  || { echo "FAIL: ff_producer build"; exit 1; }
PRE="$BUILD/libvinput-preload.so"
FAIL=0

run_one() {
  local tag="$1" profile="$2" mode="$3" expect_low="$4" expect_high="$5"
  local W="$WORK/scenarios/$tag"
  mkdir -p -m700 "$W/run"
  export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
  "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
  local dpid=$!
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
  (cd "$W" && env P13C_MODE="$mode" P13C_PROFILE="$profile" P13C_PROFILE2="${P13C_PROFILE2:-$profile}" P13C_DURATION_MS=9000 \
    P13C_RESULT="$W/result.txt" P13C_RAW_FILE="$W/raw.txt" \
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BIN" --gtest_filter='P13cE2E.ForwardsUhidRumble' >"$W/sunshine.log" 2>&1) &
  local spid=$!
  for _ in $(seq 1 200); do grep -q "^READY" "$W/result.txt" 2>/dev/null && break; sleep 0.05; done
  VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>&1 || true
  local node
  node=$(python3 -c "import json;d=json.load(open('$W/devlist.json'));print([x['event_node'] for x in d['devices'] if x.get('ff')][0])" 2>/dev/null || echo "")
  if [ -z "$node" ]; then
    # A missing node is a failure for P14 (the profile must be supported),
    # never a pass. Evidence is preserved in the scenario dir.
    echo "$tag FAIL no-ff-device-node"
    echo "FAIL no-ff-device-node" > "$W/verdict.txt"
    FAIL=1
    kill "$spid" 2>/dev/null || true; wait "$spid" 2>/dev/null || true
    kill "$dpid" 2>/dev/null || true; wait "$dpid" 2>/dev/null || true
    rm -rf "$OUT/$tag"; cp -a "$W" "$OUT/$tag" 2>/dev/null || true
    return
  fi
  LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$WORK/ff_producer" "$node" asym >"$W/producer.log" 2>&1
  local prc=$?
  wait "$spid"; local src=$?
  kill "$dpid" 2>/dev/null || true; wait "$dpid" 2>/dev/null || true
  set +e
  python3 "$ROOT/tests/upstream/p13c/e2e_parser.py" ds_asym "$W/producer.log" "$W/result.txt" "$W/raw.txt" > "$W/parser.log" 2>&1
  local parc=$?
  set -e 2>/dev/null || true
  if [ "$prc" -eq 0 ] && [ "$src" -eq 0 ] && [ "$parc" -eq 0 ]; then
    echo "$tag PASS (node=$node expect=$expect_low/$expect_high)"
    echo "PASS" > "$W/verdict.txt"
  else
    echo "$tag FAIL (producer=$prc sunshine=$src parser=$parc)"
    echo "FAIL" > "$W/verdict.txt"
    FAIL=1
  fi
  rm -rf "$OUT/$tag"; cp -a "$W" "$OUT/$tag" 2>/dev/null || { echo "FAIL: evidence copy failed for $tag"; FAIL=1; }
}

run_mixed() {
  local tag="$1" profile1="$2" profile2="$3" pscen="$4"
  local W="$WORK/scenarios/$tag"
  mkdir -p -m700 "$W/run"
  export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
  "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
  local dpid=$!
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
  (cd "$W" && env P13C_MODE=evdev_legacy P13C_PROFILE="$profile1" P13C_PROFILE2="$profile2" \
    P13C_DURATION_MS=9000 P13C_SLOTS=2 P13C_RESULT="$W/result.txt" P13C_RAW_FILE="$W/raw.txt" \
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BIN" --gtest_filter='P13cE2E.ForwardsUhidRumble' >"$W/sunshine.log" 2>&1) &
  local spid=$!
  for _ in $(seq 1 200); do grep -q "^READY" "$W/result.txt" 2>/dev/null && break; sleep 0.05; done
  VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>&1 || true
  local nodes node1 node2
  nodes=$(python3 -c "import json;d=json.load(open('$W/devlist.json'));print(' '.join(sorted([x['event_node'] for x in d['devices'] if x.get('ff')], key=lambda s:int(s.rsplit('event',1)[1]))))" 2>/dev/null || echo "")
  node1=$(echo "$nodes" | awk '{print $1}')
  node2=$(echo "$nodes" | awk '{print $2}')
  if [ -z "$node1" ] || [ -z "$node2" ]; then
    echo "$tag FAIL no-two-ff-nodes (found: $nodes)"
    echo "FAIL no-two-ff-nodes" > "$W/verdict.txt"
    FAIL=1
    kill "$spid" 2>/dev/null || true; wait "$spid" 2>/dev/null || true
    kill "$dpid" 2>/dev/null || true; wait "$dpid" 2>/dev/null || true
    rm -rf "$OUT/$tag"; cp -a "$W" "$OUT/$tag" 2>/dev/null || true
    return
  fi
  LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$WORK/ff_producer" "$node1" multi "$node2" >"$W/producer.log" 2>&1
  local prc=$?
  wait "$spid"; local src=$?
  kill "$dpid" 2>/dev/null || true; wait "$dpid" 2>/dev/null || true
  python3 "$ROOT/tests/upstream/p13c/e2e_parser.py" "$pscen" "$W/producer.log" "$W/result.txt" "$W/raw.txt" > "$W/parser.log" 2>&1
  local parc=$?
  if [ "$prc" -eq 0 ] && [ "$src" -eq 0 ] && [ "$parc" -eq 0 ]; then
    echo "$tag PASS (nodes=$node1,$node2)"
    echo "PASS" > "$W/verdict.txt"
  else
    echo "$tag FAIL (producer=$prc sunshine=$src parser=$parc)"
    echo "FAIL" > "$W/verdict.txt"
    FAIL=1
  fi
  rm -rf "$OUT/$tag"; cp -a "$W" "$OUT/$tag" 2>/dev/null || { echo "FAIL: evidence copy failed for $tag"; FAIL=1; }
}

# FF quantization: magnitude/256 byte, libvirtualhid decode byte*257.
# strong=40000 -> 156*257=40092, weak=30000 -> 117*257=30069.
run_sdl() {
  local tag="$1" checker="$2" libname="$3"
  local W="$WORK/scenarios/$tag"
  mkdir -p -m700 "$W/run"
  export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
  "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
  local dpid=$!
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
  (cd "$W" && env P13C_MODE=evdev_legacy P13C_PROFILE=ds5 P13C_DURATION_MS=12000 \
    P13C_RESULT="$W/result.txt" P13C_RAW_FILE="$W/raw.txt" \
    LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    "$BIN" --gtest_filter='P13cE2E.ForwardsUhidRumble' >"$W/sunshine.log" 2>&1) &
  local spid=$!
  for _ in $(seq 1 200); do grep -q "^READY" "$W/result.txt" 2>/dev/null && break; sleep 0.05; done
  LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    "$checker" >"$W/sdl.log" 2>&1
  local src2=$?
  wait "$spid"; local src=$?
  kill "$dpid" 2>/dev/null || true; wait "$dpid" 2>/dev/null || true
  if [ "$src2" -eq 0 ] && [ "$src" -eq 0 ] && grep -q "FB .* 3 40092 30069" "$W/result.txt"; then
    echo "$tag PASS ($libname rumble reached feedback queue)"
    echo "PASS" > "$W/verdict.txt"
  else
    echo "$tag FAIL (sdl=$src2 sunshine=$src)"
    echo "FAIL" > "$W/verdict.txt"
    FAIL=1
  fi
  rm -rf "$OUT/$tag"; cp -a "$W" "$OUT/$tag" 2>/dev/null || { echo "FAIL: evidence copy failed for $tag"; FAIL=1; }
}

run_one ds5bt_e2e ds5 evdev_legacy 40092 30069
run_one ds4bt_e2e ds4 evdev_legacy 40092 30069
run_mixed ds5_ds4_multi ds5 ds4 multi_ps_evdev
run_mixed ds5_switch_multi ds5 switch multi_mixed_evdev

# SDL checks (evdev path only; HIDAPI route is not provided by this stack).
if pkg-config --exists sdl2 2>/dev/null; then
  if gcc -O2 $(pkg-config --cflags sdl2) "$SCRIPT_DIR/sdl_ps_check.c" -o "$WORK/sdl2_check" $(pkg-config --libs sdl2) >"$WORK/sdl2_build.log" 2>&1; then
    run_sdl sdl2_ds5 "$WORK/sdl2_check" SDL2
  else
    echo "sdl2_ds5 BLOCKED build-failed (see sdl2_build.log in work dir)"; FAIL=1
  fi
else
  echo "sdl2_ds5 BLOCKED pkg-config-sdl2-missing"; FAIL=1
fi
if pkg-config --exists sdl3 2>/dev/null; then
  if gcc -O2 $(pkg-config --cflags sdl3) "$SCRIPT_DIR/sdl3_ps_check.c" -o "$WORK/sdl3_check" $(pkg-config --libs sdl3) >"$WORK/sdl3_build.log" 2>&1; then
    run_sdl sdl3_ds5 "$WORK/sdl3_check" SDL3
  else
    echo "sdl3_ds5 BLOCKED build-failed (see sdl3_build.log in work dir)"; FAIL=1
  fi
else
  echo "sdl3_ds5 BLOCKED pkg-config-sdl3-missing"; FAIL=1
fi

if [ "$FAIL" -ne 0 ]; then
  echo "FAIL: p14 ps e2e (logs in $OUT)"
  exit 1
fi
echo "PASS: p14 ps e2e (ds5bt, ds4bt via Sunshine harness)"
