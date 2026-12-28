#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P16b M5 policy checks for hidraw:
#  - deny: real /dev/hidrawN opens are refused (EACCES)
#  - allow (deny unset): real hidraw opens pass through
#  - nonexistent virtual minor: ENOENT from the broker
#  - VINPUT_MODE=off: full passthrough (virtual node is a real ENOENT)
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d /tmp/opencode/p16b_policy.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT
mkdir -p "$SCRIPT_DIR/results/policy"

PRE="$BUILD/libvinput-preload.so"
export XDG_RUNTIME_DIR="$WORK/run" VINPUT_SOCKET="$WORK/run/control.sock"
mkdir -p -m700 "$XDG_RUNTIME_DIR"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
DPID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done

probe_open() { # $1=node ; prints errno number or ok
  python3 - "$1" <<'PYEOF'
import os, sys, errno
try:
    fd = os.open(sys.argv[1], os.O_RDONLY | os.O_NONBLOCK)
    os.close(fd)
    print("OK")
except OSError as e:
    print(e.errno)
PYEOF
}

FAIL=0
REAL_NODE=$(ls /dev/hidraw* 2>/dev/null | head -1)
echo "real node: ${REAL_NODE:-none}"

# deny mode: real hidraw refused
if [ -n "$REAL_NODE" ]; then
  R=$(LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny python3 -c "
import os,sys
try:
    fd=os.open('$REAL_NODE', os.O_RDONLY|os.O_NONBLOCK); os.close(fd); print('OK')
except OSError as e: print(e.errno)")
  echo "deny real $REAL_NODE -> $R"
  [ "$R" = "13" ] || FAIL=1
  # allow mode: real hidraw open is passed through to the OS (the host
  # node is root-only in this container, so the kernel answers EACCES;
  # the passthrough itself is proven by the syscall appearing in strace,
  # which the deny case above must NOT show).
  LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer \
    strace -f -e trace=openat -o "$WORK/allow.strace" python3 -c "
import os,sys
try:
    fd=os.open('$REAL_NODE', os.O_RDONLY|os.O_NONBLOCK); os.close(fd)
except OSError:
    pass" 2>/dev/null
  if grep -q "openat(AT_FDCWD, \"$REAL_NODE\"" "$WORK/allow.strace"; then
    echo "allow real $REAL_NODE -> passthrough openat observed"
  else
    echo "allow real $REAL_NODE -> NO passthrough openat observed"
    FAIL=1
  fi
  LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
    strace -f -e trace=openat -o "$WORK/deny.strace" python3 -c "
import os,sys
try:
    fd=os.open('$REAL_NODE', os.O_RDONLY|os.O_NONBLOCK); os.close(fd)
except OSError:
    pass" 2>/dev/null
  if grep -q "openat(AT_FDCWD, \"$REAL_NODE\"" "$WORK/deny.strace"; then
    echo "deny real $REAL_NODE -> LEAKED passthrough openat"
    FAIL=1
  else
    echo "deny real $REAL_NODE -> no passthrough (preload refused)"
  fi
else
  echo "NOTE: no real hidraw node on this host; deny/allow real checks skipped"
fi

# nonexistent virtual minor under deny consumer
R=$(LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny python3 -c "
import os,sys
try:
    fd=os.open('/dev/hidraw1999', os.O_RDONLY|os.O_NONBLOCK); os.close(fd); print('OK')
except OSError as e: print(e.errno)")
echo "nonexistent virtual /dev/hidraw1999 -> $R"
[ "$R" = "2" ] || FAIL=1

# mode off: virtual path is not intercepted (real ENOENT, no broker needed)
R=$(LD_PRELOAD="$PRE" VINPUT_MODE=off python3 -c "
import os,sys
try:
    fd=os.open('/dev/hidraw1000', os.O_RDONLY|os.O_NONBLOCK); os.close(fd); print('OK')
except OSError as e: print(e.errno)")
echo "mode=off /dev/hidraw1000 -> $R"
[ "$R" = "2" ] || FAIL=1

kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true

{
  echo "policy checks done FAIL=$FAIL"
} > "$SCRIPT_DIR/results/policy/policy.log"
if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p16b policy checks (deny/allow/nonexistent/off)"
  exit 0
fi
echo "FAIL: p16b policy checks (logs under $WORK)"
exit 1
