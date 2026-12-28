#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P16c strict UHID protocol differential: the same strict producer
# (raw /dev/uhid, deterministic GET/SET replies, exact event logging)
# and the same hidraw checker run on the real kernel and under
# libvirtualinput. Compares checker results (compare_hidraw.py) and the
# creator-side UHID event sequences (types, rnum, rtype, sizes, data).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d /tmp/opencode/p16c_strict.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT
mkdir -p "$SCRIPT_DIR/results/strict"
echo "kernel: $(uname -r)" > "$WORK/kernel.txt"

[ -x "$BUILD/uhid_strict_producer" ] || { echo "FAIL: build uhid_strict_producer first"; exit 1; }
PRE="$BUILD/libvinput-preload.so"
UDEVLIB="$BUILD/libvinput-udev.so"
CHECK="$WORK/hidraw_ref_check"
gcc -O2 -Wall -Wextra -o "$CHECK" "$SCRIPT_DIR/../p16a/hidraw_ref_check.c" 2>"$WORK/check_build.log" \
  || { cat "$WORK/check_build.log" >&2; echo "FAIL: checker build"; exit 1; }
python3 "$SCRIPT_DIR/compare_hidraw.py" "$WORK/nope" "$WORK/nope" >/dev/null 2>&1
[ "$?" -eq 1 ] || { echo "FAIL: compare_hidraw self-check"; exit 1; }

run_kernel() {
  local W="$WORK/kernel"
  mkdir -p "$W"
  env -u LD_PRELOAD timeout 150 "$BUILD/uhid_strict_producer" strict1 >"$W/creator.log" 2>&1 &
  local CPID=$!
  timeout 140 "$CHECK" strict1 057e:2009:5 switch "$W/delete-now" >"$W/check.log" 2>&1 &
  local KP=$!
  for _ in $(seq 1 600); do
    [ -e "$W/delete-now" ] && break
    kill -0 $KP 2>/dev/null || break
    sleep 0.1
  done
  kill $CPID 2>/dev/null || true
  wait $CPID 2>/dev/null || true
  wait $KP; local krc=$?
  echo "[kernel] checker-rc=$krc"
  [ "$krc" -eq 0 ]
}

run_preload() {
  local W="$WORK/preload"
  mkdir -p "$W/run"
  export XDG_RUNTIME_DIR="$W/run" VINPUT_SOCKET="$W/run/control.sock"
  "$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 &
  local DPID=$!
  for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
  ( for _ in $(seq 1 300); do
      VINPUT_SOCKET="$VINPUT_SOCKET" "$ROOT/target/debug/vinputctl" list --json > "$W/devlist.json" 2>/dev/null || true
      grep -q "hidraw_node" "$W/devlist.json" 2>/dev/null && break
      sleep 0.05
    done ) &
  local POLL=$!
  LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    timeout 150 "$BUILD/uhid_strict_producer" strict1 >"$W/creator.log" 2>&1 &
  local CPID=$!
  wait $POLL 2>/dev/null || true
  local NODE
  NODE=$(python3 -c "
import json
d=json.load(open('$W/devlist.json'))
print([x['hidraw_node'] for x in d['devices'] if x.get('hidraw_node')][0])" 2>/dev/null)
  if [ -z "$NODE" ]; then
    echo "[preload] FAIL: no hidraw_node in devlist"
    kill $CPID $DPID 2>/dev/null || true
    return 1
  fi
  LD_PRELOAD="$PRE:$UDEVLIB" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    HIDRAW_NODE="$NODE" timeout 140 "$CHECK" strict1 057e:2009:5 switch "$W/delete-now" >"$W/check.log" 2>&1 &
  local KP=$!
  for _ in $(seq 1 600); do
    [ -e "$W/delete-now" ] && break
    kill -0 $KP 2>/dev/null || break
    sleep 0.1
  done
  kill $CPID 2>/dev/null || true
  wait $CPID 2>/dev/null || true
  wait $KP; local krc=$?
  kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true
  echo "[preload] checker-rc=$krc node=$NODE"
  [ "$krc" -eq 0 ]
}

FAIL=0
run_kernel || FAIL=1
run_preload || FAIL=1

if [ "$FAIL" -eq 0 ]; then
  if python3 "$SCRIPT_DIR/compare_hidraw.py" "$WORK/kernel/check.log" "$WORK/preload/check.log" >"$WORK/compare_check.log" 2>&1; then
    echo "checker comparison PASS"
  else
    cat "$WORK/compare_check.log" >&2
    FAIL=1
  fi
  # Creator-side UHID event sequences (ids normalized: allocation counters differ).
  python3 - "$WORK/kernel/creator.log" "$WORK/preload/creator.log" >"$WORK/compare_creator.log" <<'PYEOF'
import re, sys
def evlines(path):
    # Compare only checker-driven protocol operations: GET/SET_REPORT
    # events (exact rnum/rtype/size/data) and large OUTPUT writes.
    # Small 0x01 subcommand packets originate from the kernel driver's
    # own init sequence (whose timing counters differ by design from the
    # broker's static init packets) and are not checker operations.
    out = []
    for line in open(path, errors="replace"):
        line = line.rstrip("\n")
        if line.startswith("EV GET ") or line.startswith("EV SET "):
            out.append(re.sub(r"id=\d+", "id=N", line))
        elif line.startswith("EV OUT "):
            m = re.search(r"size=(\d+)", line)
            if m and int(m.group(1)) >= 64:
                out.append(re.sub(r"id=\d+", "id=N", line))
    return out
k = evlines(sys.argv[1]); p = evlines(sys.argv[2])
fails = []
if not k:
    fails.append("kernel creator log has no EV lines")
if k != p:
    fails.append(f"creator EV sequence mismatch\ndiff:")
    import difflib
    for ln in list(difflib.unified_diff(k, p, "kernel", "preload", lineterm=""))[:40]:
        print(ln)
print("CREATOR_VERDICT=" + ("FAIL" if fails else "PASS"))
for f in fails: print("DIFF", f)
sys.exit(1 if fails else 0)
PYEOF
  if [ "$?" -ne 0 ]; then
    cat "$WORK/compare_creator.log" >&2
    FAIL=1
  else
    echo "creator protocol comparison PASS"
  fi
fi

cp "$WORK/kernel/check.log" "$SCRIPT_DIR/results/strict/check.kernel.log" || { echo "FAIL: evidence copy check.kernel"; exit 1; }
cp "$WORK/preload/check.log" "$SCRIPT_DIR/results/strict/check.preload.log" || { echo "FAIL: evidence copy check.preload"; exit 1; }
cp "$WORK/kernel/creator.log" "$SCRIPT_DIR/results/strict/creator.kernel.log" || { echo "FAIL: evidence copy creator.kernel"; exit 1; }
cp "$WORK/preload/creator.log" "$SCRIPT_DIR/results/strict/creator.preload.log" || { echo "FAIL: evidence copy creator.preload"; exit 1; }

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p16c strict UHID protocol differential (switch profile)"
  exit 0
fi
echo "FAIL: p16c strict differential (logs under $WORK)"
exit 1
