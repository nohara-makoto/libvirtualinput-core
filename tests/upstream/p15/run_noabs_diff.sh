#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P15a: EVIOCGABS on an ABS-less device must return EINVAL (kernel
# !dev->absinfo semantics), distinct from unadvertised codes on an
# ABS-capable device (zeroed absinfo, success; covered by run_state_diff).
# Kernel side: a real keyboard evdev node without ABS bits.
# Preload side: the persistent virtual keyboard /dev/input/vinput-keyboard.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d /tmp/opencode/p15_noabs.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir"; exit 1; }
trap 'echo "work dir: $WORK"' EXIT
mkdir -p "$WORK/results"

gcc -O2 -Wall -Wextra -o "$WORK/evdev_noabs_check" "$SCRIPT_DIR/evdev_noabs_check.c" \
  || { echo "FAIL: checker build"; exit 1; }

# Kernel side: find a real evdev node advertising EV_KEY but no EV_ABS.
KNODE=$(python3 - <<'PYEOF'
import glob, fcntl, struct, termios
# EVIOCGBIT(EV_SYN) via fcntl.ioctl with mutable buffer.
for path in sorted(glob.glob('/dev/input/event*')):
    try:
        fd = __import__('os').open(path, __import__('os').O_RDONLY)
    except OSError:
        continue
    try:
        buf = bytearray(4)
        # _IOC(_IOC_READ, 'E', 0x06, len) EVIOCGBIT(0) = 0x80044506? build manually:
        # EVIOCGBIT(ev,len) = _IOC(_IOC_READ,'E',0x20+ev,len)?? Use known: 0x80044506 for len4 ev0? compute:
        def ioc(direction, typ, nr, size):
            return (direction << 30) | (typ << 8) | nr | (size << 16)
        req = ioc(2, ord('E'), 0x06, 4)  # EVIOCGBIT(0,4) _IOC_NR=0x06? veriy by trying
        # linux/input.h: EVIOCGNAME 0x06... EVIOCGBIT base nr is 0x06 for ev0? Actually EVIOCGBIT(0, len) nr = 0x06 is EVIOCGNAME; BIT starts at 0x20? Use ioctl number from bits: EVIOCGKEY is 0x18. BIT(0) = 0x20? We try both 0x20 and read evbit byte1 for ABS presence via _IOC_NR(EVIOCGBIT(0,0))
        req = ioc(2, ord('E'), 0x20, 4)
        fcntl.ioctl(fd, req, buf, True)
        has_abs = (buf[0] >> 3) & 1
        if has_abs:
            continue
        buf2 = bytearray(32)
        req2 = ioc(2, ord('E'), 0x20 + 1, 32)  # EVIOCGBIT(EV_KEY)
        fcntl.ioctl(fd, req2, buf2, True)
        if any(buf2):
            print(path)
            break
    except OSError:
        continue
    finally:
        __import__('os').close(fd)
PYEOF
)
echo "kernel node: ${KNODE:-none}"
if [ -n "$KNODE" ]; then
  timeout 15 "$WORK/evdev_noabs_check" "$KNODE" > "$WORK/kernel.log" 2>&1; KRC=$?
else
  KRC=2
  echo "NOABS kernel-node-not-found" > "$WORK/kernel.log"
fi
cat "$WORK/kernel.log"

# Preload side: persistent virtual keyboard (no ABS axes).
export XDG_RUNTIME_DIR="$WORK/run" VINPUT_SOCKET="$WORK/run/control.sock"
mkdir -p -m700 "$XDG_RUNTIME_DIR"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 &
DPID=$!
for _ in $(seq 1 200); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
"$ROOT/target/debug/vinputctl" persist create vinput-keyboard-v1 >"$WORK/persist.log" 2>&1 || cat "$WORK/persist.log" >&2
PRE="$BUILD/libvinput-preload.so"
LD_PRELOAD="$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny \
  timeout 15 "$WORK/evdev_noabs_check" "/dev/input/vinput-keyboard" > "$WORK/preload.log" 2>&1; PRC=$?
cat "$WORK/preload.log"
kill $DPID 2>/dev/null || true; wait $DPID 2>/dev/null || true

FAIL=0
[ "$PRC" -eq 0 ] || FAIL=1
grep -q "abs0_rc=-1 abs0_errno=22" "$WORK/preload.log" || FAIL=1
grep -q "has_abs=0" "$WORK/preload.log" || FAIL=1
if [ -n "$KNODE" ]; then
  [ "$KRC" -eq 0 ] || FAIL=1
  grep -q "abs0_rc=-1 abs0_errno=22" "$WORK/kernel.log" || FAIL=1
else
  echo "NOTE: no ABS-less real keyboard node on this host; kernel side BLOCKED (preload assertion still checked)"
fi
if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p15a no-ABS EVIOCGABS EINVAL"
  cp "$WORK/kernel.log" "$WORK/preload.log" "$SCRIPT_DIR/results/" || { echo "FAIL: evidence copy"; exit 1; }
  # disambiguate names in results/
  mv "$SCRIPT_DIR/results/kernel.log" "$SCRIPT_DIR/results/noabs_kernel.log" || { echo "FAIL: evidence rename"; exit 1; }
  mv "$SCRIPT_DIR/results/preload.log" "$SCRIPT_DIR/results/noabs_preload.log" || { echo "FAIL: evidence rename"; exit 1; }
  exit 0
fi
echo "FAIL: p15a no-ABS check (logs under $WORK)"
exit 1
