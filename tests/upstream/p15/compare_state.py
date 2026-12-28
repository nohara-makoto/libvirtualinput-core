#!/usr/bin/env python3
"""Compare evdev STATE/STATIC query dumps: real kernel vs preload (P15a).

Exact comparison of per-ioctl return codes and errnos (no normalization);
a successful ioctl's errno is recorded but only compared on failure
(rc < 0), where both sides must agree exactly. Phases in which the probe
holds state1 must actually contain the pressed keys / tilted axes on
BOTH sides (a both-neutral match is not a pass).

Usage: compare_state.py REAL_GAMEPAD REAL_TOUCH PRE_GAMEPAD PRE_TOUCH
Exit 0 = PASS, 1 = FAIL.
"""
import re
import sys

PHASES = ["initial", "unread", "after-drain", "fresh-open", "dup", "later", "final", "after-delete"]
STATE_RE = re.compile(
    r"STATE (\S+) t=\d+ keyrc=(-?\d+) keyerrno=(\d+) keys=(.*?) abs=(.*?) "
    r"mtslots_rc=(-?\d+) mtslots_errno=(\d+) mt=(\S+)")
STATIC_RE = re.compile(
    r"STATIC (\S+) name_rc=(-?\d+) name_errno=(\d+) id_rc=(-?\d+) id_errno=(\d+) "
    r"bit_rc=(-?\d+) bit_errno=(\d+) prop_rc=(-?\d+) prop_errno=(\d+) "
    r"uniq_rc=(-?\d+) uniq_errno=(\d+)")


def parse_states(path):
    out, statics = {}, {}
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return out, statics
    for line in lines:
        m = STATE_RE.match(line)
        if m:
            phase, krc, kerr, keys, absval, mrc, merr, mt = m.groups()
            out[phase] = (int(krc), int(kerr), keys, absval, int(mrc), int(merr), mt)
            continue
        m = STATIC_RE.match(line)
        if m:
            statics[m.group(1)] = tuple(int(x) for x in m.groups()[1:])
    return out, statics


def norm(t):
    # Compare errno only where the ioctl failed (rc<0); on success the
    # recorded errno is whatever the caller left behind (undefined).
    krc, kerr, keys, absval, mrc, merr, mt = t
    return (krc, kerr if krc < 0 else 0, keys, absval,
            mrc, merr if mrc < 0 else 0, mt)


def norm_static(t):
    out = []
    for i in range(0, len(t), 2):
        rc, err = t[i], t[i + 1]
        out += [rc, err if rc < 0 else 0]
    return tuple(out)


def check_expected(label, side, states, failures):
    if label != "gamepad":
        dele = states.get("after-delete")
        if dele and not (dele[0] == -1 and dele[1] == 19):
            failures.append(f"{label}:{side}:after-delete expected keyrc=-1 errno=ENODEV(19), got rc={dele[0]} errno={dele[1]}")
        return
    # state1 (probe) hold: keys 304 (south) and 310 (left shoulder);
    # stick raw 191/159, LT raw 191 at code 2. Require these actually
    # present in hold phases.
    for phase in ("unread", "after-drain", "fresh-open", "dup", "later", "final"):
        st = states.get(phase)
        if not st:
            continue
        keys = set(st[2].split(",")) if st[2] else set()
        absmap = dict()
        for kv in st[3].split(","):
            if ":" in kv:
                c, v = kv.split(":")
                absmap[int(c)] = int(v)
        if not {"304", "310"}.issubset(keys):
            failures.append(f"{label}:{side}:{phase} expected keys 304,310 present, got '{st[2]}'")
        if absmap.get(0) != 191 or absmap.get(2) != 191:
            failures.append(f"{label}:{side}:{phase} expected tilted axes 0:191,2:191 present, got '{st[3]}'")
    init = states.get("initial")
    if init:
        if init[2]:
            failures.append(f"{label}:{side}:initial expected no keys, got '{init[2]}'")
        absmap = dict(kv.split(":") for kv in init[3].split(",") if ":" in kv)
        if absmap.get("0") != "128":
            failures.append(f"{label}:{side}:initial expected neutral axis 0:128, got '{init[3]}'")
    dele = states.get("after-delete")
    if dele:
        if not (dele[0] == -1 and dele[1] == 19):
            failures.append(f"{label}:{side}:after-delete expected keyrc=-1 errno=ENODEV(19), got rc={dele[0]} errno={dele[1]}")


def compare(label, real_path, pre_path, failures):
    real, rstatic = parse_states(real_path)
    pre, pstatic = parse_states(pre_path)
    for phase in PHASES:
        r = real.get(phase)
        p = pre.get(phase)
        if r is None or p is None:
            failures.append(f"{label}:{phase} missing (real={'y' if r else 'n'} preload={'y' if p else 'n'})")
            continue
        if norm(r) != norm(p):
            failures.append(f"{label}:{phase} mismatch\n  kernel ={norm(r)}\n  preload={norm(p)}")
    for phase in ("initial", "after-delete"):
        r = rstatic.get(phase)
        p = pstatic.get(phase)
        if r is None or p is None:
            failures.append(f"{label}:static-{phase} missing (real={'y' if r else 'n'} preload={'y' if p else 'n'})")
            continue
        if norm_static(r) != norm_static(p):
            failures.append(f"{label}:static-{phase} mismatch\n  kernel ={norm_static(r)}\n  preload={norm_static(p)}")
        if phase == "after-delete":
            # Every static ioctl must fail with ENODEV after deletion.
            for i in range(0, len(r), 2):
                if not (r[i] == -1 and r[i + 1] == 19):
                    failures.append(f"{label}:static-after-delete kernel ioctl#{i//2} expected -1/ENODEV, got rc={r[i]} errno={r[i+1]}")
    check_expected(label, "kernel", real, failures)
    check_expected(label, "preload", pre, failures)
    return failures


def main():
    if len(sys.argv) != 5:
        print("usage: compare_state.py REAL_GAMEPAD REAL_TOUCH PRE_GAMEPAD PRE_TOUCH", file=sys.stderr)
        return 2
    failures = []
    compare("gamepad", sys.argv[1], sys.argv[3], failures)
    compare("touchpad", sys.argv[2], sys.argv[4], failures)
    for f in failures:
        print(f"DIFF {f}")
    print("VERDICT=" + ("FAIL" if failures else "PASS"))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
