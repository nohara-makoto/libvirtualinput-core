#!/usr/bin/env python3
"""Compare P15a touch-sequence and flood/SYN_DROPPED dumps (kernel vs preload).

Usage:
  compare_sync.py touch REAL_TOUCH_LOG PRE_TOUCH_LOG
  compare_sync.py flood REAL_FLOOD_LOG PRE_FLOOD_LOG
Exact per-phase comparison plus mandatory value assertions (a phase in
which both sides merely agree on neutral/idle values is a FAIL).
Exit 0 = PASS, 1 = FAIL.
"""
import re
import sys

STATE_RE = re.compile(
    r"STATE (\S+) t=\d+ keyrc=(-?\d+) keyerrno=(\d+) keys=(.*?) abs=(.*?) "
    r"mtslots_rc=(-?\d+) mtslots_errno=(\d+) mt=(\S+) slotabs=(-?\d+)")


def parse(path):
    states = {}
    extra = {}
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return states, extra
    for line in lines:
        m = STATE_RE.match(line)
        if m:
            phase, krc, kerr, keys, absval, mrc, merr, mt, slotabs = m.groups()
            states[phase] = (int(krc), int(kerr), keys, absval, int(mrc), int(merr), mt, int(slotabs))
            continue
        m = re.match(r"CLIENT2DRAIN count=(\d+) doubletap_down=(\d) doubletap_up=(\d) syn_dropped=(\d+)", line)
        if m:
            extra["client2drain"] = tuple(int(x) for x in m.groups())
            continue
        m = re.match(r"FLOOD drained=(\d+) syn_dropped=(\d+)", line)
        if m:
            extra["flood"] = tuple(int(x) for x in m.groups())
    return states, extra


def keyset(s):
    return set() if s in ("", "SKIP") else set(s.split(","))


def absmap(s):
    out = {}
    for kv in s.split(","):
        if ":" in kv:
            c, v = kv.split(":")
            out[int(c)] = int(v)
    return out


def norm(t):
    krc, kerr, keys, absval, mrc, merr, mt, slotabs = t
    return (krc, kerr if krc < 0 else 0, keys, absval,
            mrc, merr if mrc < 0 else 0, mt, slotabs)


def touch_assert(label, side, states, failures):
    def need(phase, cond, what):
        st = states.get(phase)
        if not st:
            failures.append(f"{label}:{side}:{phase} missing for assertion ({what})")
            return
        if not cond(st):
            failures.append(f"{label}:{side}:{phase} assertion failed ({what}): {st}")

    def mt(st):
        a, b = st[6].split(",")
        return int(a), int(b)

    need("touch1", lambda st: {"330", "325"}.issubset(keyset(st[2])) and "333" not in keyset(st[2]),
         "1 finger: BTN_TOUCH+TOOL_FINGER set, DOUBLETAP clear")
    need("touch1", lambda st: mt(st)[0] != -1 and mt(st)[1] == -1, "1 finger: slot0 active, slot1 inactive")
    need("touch1", lambda st: st[7] == 0, "slotabs==0 after first contact")
    for ph in ("touch2", "fresh-touch2"):
        # Kernel finger-count semantics: TOOL_FINGER (325) is set only for
        # exactly one contact; with two contacts it clears and
        # TOOL_DOUBLETAP (333) sets instead.
        need(ph, lambda st: {"330", "333"}.issubset(keyset(st[2])) and "325" not in keyset(st[2]),
             "2 fingers: TOUCH+DOUBLETAP set, FINGER clear")
        need(ph, lambda st: mt(st)[0] != -1 and mt(st)[1] != -1, "2 fingers: both slots active")
        need(ph, lambda st: st[7] == 1, "slotabs==1 (last flushed slot)")
    need("partial", lambda st: {"330", "325"}.issubset(keyset(st[2])) and "333" not in keyset(st[2]),
         "partial release: DOUBLETAP cleared, FINGER remains")
    need("partial", lambda st: mt(st)[0] != -1 and mt(st)[1] == -1, "partial: slot0 active, slot1 released")
    need("released", lambda st: not ({"330", "325", "333"} & keyset(st[2])), "full release: no finger keys")
    need("released", lambda st: mt(st) == (-1, -1), "full release: both slots inactive")
    need("released", lambda st: st[7] == 0, "slotabs==0 after final slot flush")


def compare_touch(real_path, pre_path, failures):
    rs, re_ = parse(real_path)
    ps, pe = parse(pre_path)
    phases = ["initial", "touch1", "touch2", "fresh-touch2", "partial", "released",
              "c2-touch1", "c2-touch2", "c2-partial", "c2-released"]
    for phase in phases:
        r, p = rs.get(phase), ps.get(phase)
        if r is None or p is None:
            failures.append(f"touch:{phase} missing (real={'y' if r else 'n'} preload={'y' if p else 'n'})")
            continue
        if norm(r) != norm(p):
            failures.append(f"touch:{phase} mismatch\n  kernel ={norm(r)}\n  preload={norm(p)}")
    touch_assert("touch", "kernel", rs, failures)
    touch_assert("touch", "preload", ps, failures)
    for side, extra in (("kernel", re_), ("preload", pe)):
        d = extra.get("client2drain")
        if not d:
            failures.append(f"touch:{side} CLIENT2DRAIN missing")
        elif not (d[1] == 1 and d[2] == 1):
            failures.append(f"touch:{side} client2 drain must contain doubletap down+up, got {d}")
        elif d[0] == 0:
            failures.append(f"touch:{side} client2 drain empty")


def compare_flood(real_path, pre_path, failures):
    rs, re_ = parse(real_path)
    ps, pe = parse(pre_path)
    r, p = rs.get("final-flood"), ps.get("final-flood")
    if r is None or p is None:
        failures.append(f"flood:final-flood missing (real={'y' if r else 'n'} preload={'y' if p else 'n'})")
    elif norm(r) != norm(p):
        failures.append(f"flood:final-flood mismatch\n  kernel ={norm(r)}\n  preload={norm(p)}")
    for side, states, extra in (("kernel", rs, re_), ("preload", ps, pe)):
        f = extra.get("flood")
        if not f:
            failures.append(f"flood:{side} FLOOD line missing")
        elif f[1] < 1:
            failures.append(f"flood:{side} expected SYN_DROPPED after unread flood, got {f}")
        st = states.get("final-flood")
        if st and absmap(st[3]).get(0) != 191:
            failures.append(f"flood:{side} expected final stick 0:191, got '{st[3]}'")


def main():
    if len(sys.argv) != 4 or sys.argv[1] not in ("touch", "flood"):
        print("usage: compare_sync.py <touch|flood> REAL_LOG PRE_LOG", file=sys.stderr)
        return 2
    failures = []
    if sys.argv[1] == "touch":
        compare_touch(sys.argv[2], sys.argv[3], failures)
    else:
        compare_flood(sys.argv[2], sys.argv[3], failures)
    for f in failures:
        print(f"DIFF {f}")
    print("VERDICT=" + ("FAIL" if failures else "PASS"))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
