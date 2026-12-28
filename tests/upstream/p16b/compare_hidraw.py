#!/usr/bin/env python3
"""Compare hidraw reference dumps (kernel vs preload) on stable fields.

Usage: compare_hidraw.py KERNEL_LOG PRELOAD_LOG
Compares descriptor size/hash, rawinfo/name/phys/uniq, feature rc/errno,
write result and first-report length/id. Timing-dependent read counts
and node names/sysfs paths are recorded but not compared.
Exit 0 = PASS, 1 = FAIL.
"""
import re
import sys

PATTERNS = [
    ("rdescsize", r"HIDRAW rdescsize rc=(-?\d+) errno=(\d+) size=(-?\d+)"),
    ("rdesc", r"HIDRAW rdesc rc=(-?\d+) errno=(\d+) returned_size=(\d+) fnv1a=(0x[0-9a-f]+)"),
    ("rawinfo", r"HIDRAW rawinfo rc=(-?\d+) errno=(\d+) bustype=(\d+) vendor=0x([0-9a-f]+) product=0x([0-9a-f]+)"),
    ("rawname", r"HIDRAW rawname rc=(-?\d+) errno=(\d+) value=\[(.*)\]"),
    ("rawphys", r"HIDRAW rawphys rc=(-?\d+) errno=(\d+) value=\[(.*)\]"),
    ("rawuniq", r"HIDRAW rawuniq rc=(-?\d+) errno=(\d+) value=\[(.*)\]"),
    ("first-report-len", r"HIDRAW first-report-len=(\d+) id=(\d+)"),
    ("write-output", r"HIDRAW write-output id=0x([0-9a-f]+) len=(\d+) written=(-?\d+) errno=(\d+)"),
]


def extract(path):
    out = {}
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return out
    for line in lines:
        for name, pat in PATTERNS:
            m = re.search(pat, line)
            if m:
                out.setdefault(name, []).append(m.groups())
    # feature lines keyed by id+op
    for line in lines:
        m = re.search(r"HIDRAW feature-get id=0x([0-9a-f]+) rc=(-?\d+) errno=(\d+) nonzero_bytes=(\d+)", line)
        if m:
            out.setdefault("feature-get", []).append(m.groups())
        m = re.search(r"HIDRAW feature-set id=0x([0-9a-f]+) rc=(-?\d+) errno=(\d+)", line)
        if m:
            out.setdefault("feature-set", []).append(m.groups())
        m = re.search(r"HIDRAW after-delete (\S+) rc=(-?\d+) errno=(\d+)", line)
        if m:
            out.setdefault("after-delete", []).append(m.groups())
        m = re.search(r"EDGE (\S+) rc=(-?\d+) errno=(\d+)", line)
        if m:
            out.setdefault("edge", []).append(m.groups())
    return out


def norm(name, vals):
    # errno only compared when rc<0 for rc-bearing patterns
    res = []
    for v in vals:
        if name in ("rdescsize", "rdesc", "rawinfo", "rawname", "rawphys", "rawuniq"):
            rc = int(v[0])
            res.append((rc, v[1] if rc < 0 else "0") + v[2:])
        elif name in ("feature-get", "feature-set"):
            rc = int(v[1])
            res.append((v[0], rc, v[2] if rc < 0 else "0") + v[3:])
        elif name == "edge":
            rc = int(v[1])
            res.append((v[0], rc, v[2] if rc < 0 else "0"))
        elif name == "after-delete":
            rc = int(v[1])
            res.append((v[0], rc, v[2] if rc < 0 else "0"))
        else:
            res.append(v)
    return res


def main():
    if len(sys.argv) != 3:
        print("usage: compare_hidraw.py KERNEL_LOG PRELOAD_LOG", file=sys.stderr)
        return 2
    k = extract(sys.argv[1])
    p = extract(sys.argv[2])
    failures = []
    if "rdescsize" not in k:
        failures.append("kernel log has no HIDRAW rdescsize line (missing/unreadable?)")
    if "rdescsize" not in p:
        failures.append("preload log has no HIDRAW rdescsize line (missing/unreadable?)")
    for req in ("rdescsize", "rdesc", "rawinfo", "rawname", "rawphys", "rawuniq",
                "feature-get", "feature-set", "write-output", "first-report-len",
                "after-delete", "edge"):
        if req not in k:
            failures.append(f"kernel log missing required '{req}' (partial log?)")
        if req not in p:
            failures.append(f"preload log missing required '{req}' (partial log?)")
    keys = sorted(set(k) | set(p))
    for key in keys:
        kv = norm(key, k.get(key, []))
        pv = norm(key, p.get(key, []))
        if not kv or not pv:
            failures.append(f"{key} missing (kernel={'y' if kv else 'n'} preload={'y' if pv else 'n'})")
        elif kv != pv:
            failures.append(f"{key} mismatch\n  kernel ={kv}\n  preload={pv}")
    for f in failures:
        print(f"DIFF {f}")
    print("VERDICT=" + ("FAIL" if failures else "PASS"))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
