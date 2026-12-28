#!/usr/bin/env python3
"""Strict capability comparison: real-kernel probe log vs vinputd side.

Inputs:
  kernel probe log   - NODE/CAP lines from uhid_ps_probe (real kernel)
  vinputd side       - either a devlist.json (vinputctl list) or a CAP log
                       from evdev_caps_check run under preload

Verdict rules:
  - PS device sets (by name) must match exactly; missing or extra
    devices are FAIL.
  - id (bustype/vendor/product/version when both sides provide them),
    keys, abs codes + ranges, props must match exactly.
  - ff bits must match, except the documented intentional difference:
    vinputd may omit the kernel's PERIODIC-family bits {81,88,89,90}
    (FF_PERIODIC/SQUARE/TRIANGLE/SINE) because those effect types are
    not implemented; any other ff difference is FAIL.

Exit 0 = PASS, 1 = FAIL. Prints DIFF lines and a VERDICT line.
"""
import json
import re
import sys

ALLOWED_KERNEL_EXTRA_FF = {81, 88, 89, 90}


def parse_caps_log(path):
    devices = {}
    order = []
    current = {}
    for line in open(path, encoding="utf-8", errors="replace"):
        line = line.rstrip("\n")
        m = re.match(r"NODE .* name=(.*) event=(\S+) ff=", line)
        if m:
            current = {"name": m.group(1).strip(), "bits": {}, "absdetail": {}}
            devices[m.group(2)] = current
            order.append(current)
            continue
        m = re.match(r"CAP node=(\S+) ", line)
        if not m:
            continue
        node = m.group(1)
        rest = line[m.end():]
        dev = devices.get(node)
        if dev is None:
            dev = {"name": "", "bits": {}, "absdetail": {}}
            devices[node] = dev
            order.append(dev)
        mm = re.match(r"id bustype=0x([0-9a-f]+) vendor=0x([0-9a-f]+) product=0x([0-9a-f]+) version=0x([0-9a-f]+)", rest)
        if mm:
            dev["id"] = tuple(int(x, 16) for x in mm.groups())
            continue
        mm = re.match(r"name=(.*)", rest)
        if mm:
            dev["name"] = mm.group(1).strip()
            continue
        mm = re.match(r"bits type=(\d+) codes=(.*)", rest)
        if mm:
            dev["bits"][int(mm.group(1))] = [int(x) for x in mm.group(2).split(",") if x]
            continue
        mm = re.match(r"props=(.*)", rest)
        if mm:
            dev["props"] = [int(x) for x in mm.group(1).split(",") if x]
            continue
        mm = re.match(r"abs code=(\d+) min=(-?\d+) max=(-?\d+) fuzz=(-?\d+) flat=(-?\d+) resolution=(-?\d+)", rest)
        if mm:
            code = int(mm.group(1))
            dev["absdetail"][code] = {
                "min": int(mm.group(2)), "max": int(mm.group(3)),
                "fuzz": int(mm.group(4)), "flat": int(mm.group(5)),
                "resolution": int(mm.group(6)),
            }
    return order


def parse_devlist(path):
    data = json.load(open(path))
    out = []
    for dev in data["devices"]:
        name = dev.get("name", "")
        if "Controller" not in name:
            continue
        bits = {
            1: sorted(dev.get("keys") or []),
            3: sorted(a["code"] for a in (dev.get("abs") or [])),
            21: sorted(dev.get("ff") or []),
        }
        out.append({
            "name": name,
            "bits": bits,
            "props": sorted(dev.get("props") or []),
            "absdetail": {
                a["code"]: {"min": a["min"], "max": a["max"], "fuzz": a.get("fuzz", 0),
                            "flat": a.get("flat", 0), "resolution": a.get("resolution", 0)}
                for a in (dev.get("abs") or [])
            },
            "id": (dev.get("bustype"), dev.get("vendor"), dev.get("product"), dev.get("version")),
        })
    return out


def is_ps(dev):
    return "Controller" in dev.get("name", "")


def validate_devices(devices, side, failures):
    """Required-field completeness: empty sides and truncated logs must
    never PASS (P15). Every PS device needs id, key/abs/ff bitsets,
    props, and abs details for its advertised abs codes."""
    if not devices:
        failures.append(f"{side}-empty:no-ps-devices")
        return
    for d in devices:
        name = d.get("name", "?")
        if "id" not in d:
            failures.append(f"{side}-missing-id:{name}")
        for typ, lab in ((1, "keys"), (3, "abs"), (21, "ff")):
            if typ not in d.get("bits", {}):
                failures.append(f"{side}-missing-{lab}-bits:{name}")
        if "props" not in d:
            failures.append(f"{side}-missing-props:{name}")
        abs_codes = d.get("bits", {}).get(3, [])
        for code in abs_codes:
            if code not in d.get("absdetail", {}):
                failures.append(f"{side}-missing-absdetail[{code}]:{name}")


def self_test():
    """Synthetic verdict checks. Returns 0 only if every case behaves."""
    import os
    import subprocess
    import tempfile

    def dev(node, keys="304,305", ff="80,96"):
        return (
            f"NODE hid=x name=Wireless Controller event={node} ff=0\n"
            f"CAP node={node} id bustype=0x0005 vendor=0x054c product=0x0ce6 version=0x8111\n"
            f"CAP node={node} name=Wireless Controller\n"
            f"CAP node={node} bits type=1 codes={keys}\n"
            f"CAP node={node} bits type=3 codes=0,2\n"
            f"CAP node={node} bits type=21 codes={ff}\n"
            f"CAP node={node} props=\n"
            f"CAP node={node} abs code=0 min=0 max=255 fuzz=0 flat=0 resolution=0 value=128\n"
            f"CAP node={node} abs code=2 min=0 max=255 fuzz=0 flat=0 resolution=0 value=0\n"
        )

    cases = [
        # (kernel, virt, expect_pass, label)
        ("", "", False, "both-empty"),
        (dev("/dev/input/event1"), "", False, "virt-empty"),
        ("", dev("/dev/input/event1"), False, "kernel-empty"),
        (dev("/dev/input/event1"), dev("/dev/input/event1"), True, "identical"),
        (dev("/dev/input/event1"), dev("/dev/input/event1", keys="304,305,306"), False, "extra-key"),
        (dev("/dev/input/event1", ff="80,81,88,89,90,96"),
         dev("/dev/input/event1", ff="80,96"), True, "ff-periodic-allowed"),
        (dev("/dev/input/event1").replace("bits type=21", "bits type=99"),
         dev("/dev/input/event1"), False, "kernel-missing-ff-bits"),
    ]
    ok_all = True
    with tempfile.TemporaryDirectory() as td:
        for i, (kern, virt, expect_pass, label) in enumerate(cases):
            kp = os.path.join(td, f"k{i}.log")
            vp = os.path.join(td, f"v{i}.log")
            open(kp, "w").write(kern)
            open(vp, "w").write(virt)
            r = subprocess.run([sys.executable, os.path.abspath(__file__), kp, vp],
                               capture_output=True, text=True)
            passed = (r.returncode == 0 and "VERDICT=PASS" in r.stdout)
            good = passed == expect_pass
            ok_all = ok_all and good
            print(f"SELFTEST {label}: {'ok' if good else 'MISMATCH'} "
                  f"(rc={r.returncode} verdict={'PASS' if passed else 'FAIL'} expected={'PASS' if expect_pass else 'FAIL'})")
    print("SELFTEST=PASS" if ok_all else "SELFTEST=FAIL")
    return 0 if ok_all else 1


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "--self-test":
        return self_test()
    if len(sys.argv) < 3:
        print("usage: compare_caps.py KERNEL_PROBE_LOG VINPUTD_DEVLIST_JSON_OR_CAPS_LOG | --self-test", file=sys.stderr)
        return 2
    kernel = [d for d in parse_caps_log(sys.argv[1]) if is_ps(d)]
    other_path = sys.argv[2]
    if other_path.endswith(".json"):
        virt = parse_devlist(other_path)
    else:
        virt = [d for d in parse_caps_log(other_path) if is_ps(d)]
    failures = []
    validate_devices(kernel, "kernel", failures)
    validate_devices(virt, "vinputd", failures)
    print(f"kernel_ps_devices={len(kernel)} vinputd_ps_devices={len(virt)}")
    if [d["name"] for d in kernel] != [d["name"] for d in virt]:
        failures.append(f"device-set-mismatch kernel={[d['name'] for d in kernel]} vinputd={[d['name'] for d in virt]}")
    for kdev in kernel:
        vdev = next((d for d in virt if d["name"] == kdev["name"]), None)
        if vdev is None:
            failures.append(f"missing-device:{kdev['name']}")
            continue
        # id (only when both sides provide it)
        if "id" in kdev and "id" in vdev and vdev["id"][0] is not None:
            if tuple(kdev["id"]) != tuple(vdev["id"]):
                failures.append(f"id-mismatch:{kdev['name']} kernel={kdev['id']} vinputd={vdev['id']}")
        for typ, label in ((1, "keys"), (3, "abs-codes")):
            kv = sorted(kdev.get("bits", {}).get(typ, []))
            vv = sorted(vdev.get("bits", {}).get(typ, []))
            if kv != vv:
                failures.append(f"{label}-mismatch:{kdev['name']} kernel={kv} vinputd={vv}")
        # ff with the single documented allowance
        kff = set(kdev.get("bits", {}).get(21, []))
        vff = set(vdev.get("bits", {}).get(21, []))
        extra_kernel = kff - vff
        extra_virt = vff - kff
        if extra_virt or not extra_kernel.issubset(ALLOWED_KERNEL_EXTRA_FF):
            failures.append(f"ff-mismatch:{kdev['name']} kernel={sorted(kff)} vinputd={sorted(vff)}")
        kp = sorted(kdev.get("props", []))
        vp = sorted(vdev.get("props", []))
        if kp != vp:
            failures.append(f"props-mismatch:{kdev['name']} kernel={kp} vinputd={vp}")
        # abs details only for codes the kernel advertises
        kabs_codes = set(kdev.get("bits", {}).get(3, []))
        for code in sorted(kabs_codes):
            kd = kdev.get("absdetail", {}).get(code)
            vd = vdev.get("absdetail", {}).get(code)
            if kd != vd:
                failures.append(f"abs[{code}]-mismatch:{kdev['name']} kernel={kd} vinputd={vd}")
    for f in failures:
        print(f"DIFF {f}")
    if failures:
        print("VERDICT=FAIL")
        return 1
    print("VERDICT=PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
