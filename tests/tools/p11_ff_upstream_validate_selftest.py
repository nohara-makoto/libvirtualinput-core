#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# Self-contained acceptance test for tests/tools/p11_ff_upstream_validate.py
# and tests/tools/p11_ff_upstream_mutate.py (no hardware required).
#
# Builds synthetic switch/x360 logs (timeline.out + adapter.log) for the
# required SDL rumble cases, checks the validator PASSes on them, then
# applies each mutation (log edit or environment change) and checks the
# validator FAILs with the expected reason.
#
# Run: python3 tests/tools/p11_ff_upstream_validate_selftest.py
# Exit 0 = all checks passed.

import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
VALIDATE = os.path.join(HERE, "p11_ff_upstream_validate.py")
MUTATE = os.path.join(HERE, "p11_ff_upstream_mutate.py")

PROFILES = {
    "switch": "Nintendo Switch Pro Controller",
    "x360": "Xbox 360 Controller",
}

# (label, lo, hi, dur, kind) -- kind "call" has an END line;
# "short" cases (single-4000, stop-during) do not.
CASES = [
    ("amp-0", 0, 0, 500, "call"),
    ("amp-10", 6554, 6554, 500, "call"),
    ("amp-25", 16384, 16384, 500, "call"),
    ("amp-50", 32768, 32768, 500, "call"),
    ("amp-75", 49152, 49152, 500, "call"),
    ("amp-100", 65535, 65535, 500, "call"),
    ("low-only", 40000, 0, 500, "call"),
    ("high-only", 0, 40000, 500, "call"),
    ("both-40000", 40000, 40000, 500, "call"),
    ("asym-10000-20000", 10000, 20000, 500, "call"),
    ("asym-20000-10000", 20000, 10000, 500, "call"),
    ("dur-100", 30000, 30000, 100, "call"),
    ("dur-500", 30000, 30000, 500, "call"),
    ("dur-1000", 30000, 30000, 1000, "call"),
    ("dur-1500", 30000, 30000, 1500, "call"),
    ("dur-2500", 30000, 30000, 2500, "call"),
    ("dur-3000", 30000, 30000, 3000, "call"),
    ("dur-5000", 30000, 30000, 5000, "call"),
    ("single-4000", 30000, 30000, 4000, "short"),
    ("stop-during", 30000, 30000, 5000, "short"),
]

# (mutation, expected reason substring)
MUTATION_EXPECT = [
    ("amplitude", "x360 callback set mismatch"),
    ("swap", "switch raw L/R mismatch for case low-only"),
    ("drop_callback", "missing rumble callback for case low-only"),
    ("drop_stop", "missing zero rumble callback for case amp-0"),
    ("sdl_error", "SDL API error"),
]

# Additional abnormal scenarios: (name, expected reason substring).
EXTRA_SCENARIOS = [
    ("drop_x360_stop", "missing zero rumble callback for case single-4000"),
    ("drop_switch_stop", "missing zero rumble callback for case amp-10"),
    ("single_4000_ends_early", "zero callback before case stop for case single-4000"),
    ("zero_mid_case", "zero callback before case stop for case amp-10"),
    ("stop_during_zero_before_stop", "zero callback before case stop for case stop-during"),
    ("stop_during_zero_after_close", "zero callback not before CLOSE_BEGIN for case stop-during"),
    ("stop_during_zero_at_natural_end", "zero callback time mismatch for case stop-during"),
    ("single_4000_start_delay", "first rumble callback start delay exceeds tolerance for case single-4000"),
    ("nonzero_after_zero", "nonzero after zero for case amp-10"),
    ("case_spec_amplitude", "case spec mismatch for case amp-10"),
    ("case_spec_short_call", "CALL single-4000 must record lo= and hi= (required by fixed case spec)"),
    ("missing_timeline_rc", "missing timeline.rc (required)"),
]


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


M = load_module("p11_ff_upstream_mutate", MUTATE)


# Fixed expectations (independent kernel golden vectors / spec
# values).  label -> (lo, hi, el, er, cb) where el/er are the
# (low, low) / (high, high) quantized sides and cb is the
# upstream per-band max callback.  These are literals; they are not
# derived from the validator at runtime.
EXPECTED = {
    "amp-0": (0, 0, (0, 0), (0, 0), (0, 0)),
    "amp-10": (6554, 6554, (7372, 7372), (7372, 7372), (7372, 7372)),
    "amp-25": (16384, 16384, (16431, 16431), (16431, 16431), (16431, 16431)),
    "amp-50": (32768, 32768, (32861, 32861), (32861, 32861), (32861, 32861)),
    "amp-75": (49152, 49152, (49593, 49593), (49593, 49593), (49593, 49593)),
    "amp-100": (65535, 65535, (65535, 65535), (65535, 65535), (65535, 65535)),
    "low-only": (40000, 0, (40809, 40809), (0, 0), (40809, 40809)),
    "high-only": (0, 40000, (0, 0), (40809, 40809), (40809, 40809)),
    "both-40000": (40000, 40000, (40809, 40809), (40809, 40809), (40809, 40809)),
    "asym-10000-20000": (10000, 20000, (10426, 10426), (20405, 20405), (20405, 20405)),
    "asym-20000-10000": (20000, 10000, (20405, 20405), (10426, 10426), (20405, 20405)),
    "dur-100": (30000, 30000, (30134, 30134), (30134, 30134), (30134, 30134)),
    "dur-500": (30000, 30000, (30134, 30134), (30134, 30134), (30134, 30134)),
    "dur-1000": (30000, 30000, (30134, 30134), (30134, 30134), (30134, 30134)),
    "dur-1500": (30000, 30000, (30134, 30134), (30134, 30134), (30134, 30134)),
    "dur-2500": (30000, 30000, (30134, 30134), (30134, 30134), (30134, 30134)),
    "dur-3000": (30000, 30000, (30134, 30134), (30134, 30134), (30134, 30134)),
    "dur-5000": (30000, 30000, (30134, 30134), (30134, 30134), (30134, 30134)),
    "single-4000": (30000, 30000, (30134, 30134), (30134, 30134), (30134, 30134)),
    "stop-during": (30000, 30000, (30134, 30134), (30134, 30134), (30134, 30134)),
}

# Raw frame byte strings (4 bytes each) for the quantized values.
FRAME_BYTES = {
    0: "00 01 40 40",
    7372: "00 1f c0 47",
    16431: "00 49 40 52",
    32861: "00 89 40 62",
    49593: "00 af c0 6b",
    65535: "00 c9 40 72",
    40809: "00 9d 40 67",
    10426: "00 2f c0 4b",
    20405: "00 5d 40 57",
    30134: "00 81 40 60",
}


def raw_report(el, er):
    rep = [0x10, 0x00]
    rep += [int(b, 16) for b in FRAME_BYTES[el[0]].split()]
    rep += [int(b, 16) for b in FRAME_BYTES[er[0]].split()]
    return " ".join("%02x" % b for b in rep)


def zero_report():
    return raw_report((0, 0), (0, 0))


def build_timeline(pad):
    lines = ["PAD " + pad]
    t = 1000000
    for (label, lo, hi, dur, kind) in CASES:
        # Every case records its requested amplitude (fixed case
        # spec); only "call" cases get an END line.
        lines.append("CALL %s lo=%d hi=%d dur=%d t=%d rc=0"
                     % (label, lo, hi, dur, t))
        if kind == "call":
            lines.append("END %s t=%d" % (label, t + dur + 5))
        else:
            if label == "stop-during":
                lines.append("STOP %s t=%d rc=0" % (label, t + 1000))
        t += dur + 50
    # Consumer close record (required by the validator).
    lines.append("CLOSE_BEGIN close t=%d rc=0" % (t + 10))
    return lines


def build_adapter(profile):
    lines = ["0 Holding (libvirtualhid) Synthetic for 60 seconds"]
    t = 1000000
    for (label, lo, hi, dur, kind) in CASES:
        lo, hi, el, er, exp_cb = EXPECTED[label]
        if lo > 0 or hi > 0:
            if profile == "switch":
                lines.append("%d rumble %d %d raw %s"
                             % (t, exp_cb[0], exp_cb[1], raw_report(el, er)))
            else:
                lines.append("%d rumble %d %d raw " % (t, lo, hi))
            # The zero callback must appear at the case's natural end
            # (t + dur) or at the explicit STOP time (stop-during).
            if label == "stop-during":
                zt = t + 1000
            else:
                zt = t + dur
            if profile == "switch":
                lines.append("%d rumble 0 0 raw %s" % (zt, zero_report()))
            else:
                lines.append("%d rumble 0 0 raw " % (zt,))
        elif profile == "switch":
            lines.append("%d rumble 0 0 raw %s" % (t, zero_report()))
        t += dur + 50
    return lines


def write_workdir(workdir):
    for profile in ("switch", "x360"):
        d = os.path.join(workdir, profile)
        os.makedirs(d)
        tl = build_timeline(PROFILES[profile])
        with open(os.path.join(d, "timeline.out"), "w") as f:
            f.write("\n".join(tl) + "\n")
        with open(os.path.join(d, "adapter.log"), "w") as f:
            f.write("\n".join(build_adapter(profile)) + "\n")
        # timeline.rc is required by the validator.
        with open(os.path.join(d, "timeline.rc"), "w") as f:
            f.write("0\n")


def check_case_spec(workdir):
    """Verify the synthetic timeline matches the fixed case spec
    (case names, order, requested amplitudes and durations) for
    both profiles, and that stop-during's STOP is 1000 ms after
    its CALL."""
    expected = [(c[0], c[1], c[2], c[3]) for c in CASES]
    for profile in ("switch", "x360"):
        p = os.path.join(workdir, profile, "timeline.out")
        calls = []
        stop_t = None
        call_t = None
        for line in read_lines(p):
            m = re.match(r"CALL\s+(\S+)\s+(.*)", line)
            if m:
                label = m.group(1)
                rest = m.group(2)
                lo = int(re.search(r"lo=(-?\d+)", rest).group(1))
                hi = int(re.search(r"hi=(-?\d+)", rest).group(1))
                dur = int(re.search(r"dur=(\d+)", rest).group(1))
                t = int(re.search(r"t=(\d+)", rest).group(1))
                calls.append((label, lo, hi, dur))
                if label == "stop-during":
                    call_t = t
                continue
            m = re.match(r"STOP\s+(\S+)\s+t=(\d+)", line)
            if m and m.group(1) == "stop-during":
                stop_t = int(m.group(2))
        if calls != expected:
            raise AssertionError("case spec mismatch for %s:\n got: %r\n exp: %r" % (profile, calls, expected))
        if call_t is not None and stop_t is not None:
            if abs((stop_t - call_t) - 1000) > 50:
                raise AssertionError("stop-during STOP time mismatch for %s" % profile)


def run_validator(workdir):
    p = subprocess.run([sys.executable, VALIDATE, workdir],
                       capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr


def check_base(workdir):
    rc, out = run_validator(workdir)
    if rc != 0 or "RESULT: PASS (all checks passed)" not in out:
        print("base validation failed: rc=%d" % rc)
        print(out)
        return False
    return True


def check_mutation(workdir, mutation, reason):
    rc, out = run_validator(workdir)
    if rc != 1:
        print("mutation %s: expected validator FAIL (rc=1), got rc=%d" % (mutation, rc))
        print(out)
        return False
    if reason not in out:
        print("mutation %s: expected reason %r not found" % (mutation, reason))
        print(out)
        return False
    return True


# ---------------------------------------------------------------- scenarios

def read_lines(path):
    with open(path) as f:
        return f.read().splitlines()


def write_lines(path, lines):
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")


def case_t(workdir, profile, label):
    for line in read_lines(os.path.join(workdir, profile, "timeline.out")):
        if re.match(r"CALL\s+%s\b" % re.escape(label), line):
            return int(re.search(r"t=(\d+)", line).group(1))
    raise RuntimeError("CALL %s not found" % label)


def adapter_path(workdir, profile):
    return os.path.join(workdir, profile, "adapter.log")


def timeline_path(workdir, profile):
    return os.path.join(workdir, profile, "timeline.out")


def remove_adapter_lines(workdir, profile, pred):
    p = adapter_path(workdir, profile)
    out = [l for l in read_lines(p) if not pred(l)]
    write_lines(p, out)


def add_adapter_lines(workdir, profile, lines):
    p = adapter_path(workdir, profile)
    out = read_lines(p) + lines
    write_lines(p, out)


def scen_drop_x360_stop(workdir):
    # Xbox360: remove the zero stop callback of single-4000 only.
    t = case_t(workdir, "x360", "single-4000")
    zt = t + 4000
    remove_adapter_lines(workdir, "x360",
                         lambda l: re.match(r"^%d rumble 0 0 raw" % zt, l) is not None)


def scen_drop_switch_stop(workdir):
    # Switch: remove the zero stop callback of amp-10 only (amp-0 kept).
    t = case_t(workdir, "switch", "amp-10")
    zt = t + 500
    remove_adapter_lines(workdir, "switch",
                         lambda l: re.match(r"^%d rumble 0 0 raw" % zt, l) is not None)


def scen_single_4000_ends_early(workdir):
    # single-4000: vibration must end at 2000 ms, not 4000 ms.
    for prof in ("switch", "x360"):
        t = case_t(workdir, prof, "single-4000")
        zt = t + 4000
        remove_adapter_lines(workdir, prof,
                             lambda l, zt=zt: re.match(r"^%d rumble 0 0 raw" % zt, l) is not None)
        if prof == "switch":
            add_adapter_lines(workdir, prof,
                              ["%d rumble 0 0 raw %s" % (t + 2000, zero_report())])
        else:
            add_adapter_lines(workdir, prof,
                              ["%d rumble 0 0 raw " % (t + 2000)])


def scen_zero_mid_case(workdir):
    # amp-10 (dur=500): a zero callback in the middle, then non-zero
    # again, then the real stop.
    for prof in ("switch", "x360"):
        t = case_t(workdir, prof, "amp-10")
        _, _, el, er, exp_cb = EXPECTED["amp-10"]
        lines = []
        if prof == "switch":
            lines.append("%d rumble 0 0 raw %s" % (t + 250, zero_report()))
            lines.append("%d rumble %d %d raw %s"
                          % (t + 300, exp_cb[0], exp_cb[1],
                             raw_report(el, er)))
        else:
            lines.append("%d rumble 0 0 raw " % (t + 250))
            lines.append("%d rumble %d %d raw " % (t + 300, 6554, 6554))
        add_adapter_lines(workdir, prof, lines)


def remove_timeline_line(workdir, pred):
    for prof in ("switch", "x360"):
        p = timeline_path(workdir, prof)
        out = [l for l in read_lines(p) if not pred(l)]
        write_lines(p, out)


def scen_stop_during_zero_before_stop(workdir):
    # stop-during: STOP at t+1000 but the zero appears at t+970
    # (before the stop).  Must FAIL (no negative tolerance).
    for prof in ("switch", "x360"):
        t = case_t(workdir, prof, "stop-during")
        zt = t + 1000
        remove_adapter_lines(workdir, prof,
                             lambda l, zt=zt: re.match(r"^%d rumble 0 0 raw" % zt, l) is not None)
        if prof == "switch":
            add_adapter_lines(workdir, prof,
                              ["%d rumble 0 0 raw %s" % (t + 970, zero_report())])
        else:
            add_adapter_lines(workdir, prof,
                              ["%d rumble 0 0 raw " % (t + 970)])


def scen_stop_during_zero_after_close(workdir):
    # stop-during: STOP at t+1000, CLOSE_BEGIN at t+1020, but the
    # zero appears at t+1030 (outside the causality window).
    for prof in ("switch", "x360"):
        t = case_t(workdir, prof, "stop-during")
        zt = t + 1000
        remove_adapter_lines(workdir, prof,
                             lambda l, zt=zt: re.match(r"^%d rumble 0 0 raw" % zt, l) is not None)
        if prof == "switch":
            add_adapter_lines(workdir, prof,
                              ["%d rumble 0 0 raw %s" % (t + 1030, zero_report())])
        else:
            add_adapter_lines(workdir, prof,
                              ["%d rumble 0 0 raw " % (t + 1030)])
    # CLOSE_BEGIN t -> t+1020.
    for prof in ("switch", "x360"):
        p = timeline_path(workdir, prof)
        out = []
        for l in read_lines(p):
            if l.startswith("CLOSE_BEGIN close t="):
                t = case_t(workdir, prof, "stop-during")
                l = "CLOSE_BEGIN close t=%d rc=0" % (t + 1020)
            out.append(l)
        write_lines(p, out)


def scen_stop_during_zero_at_natural_end(workdir):
    # stop-during: STOP log kept at t+1000, but the zero is moved
    # to the natural end (t+5000).  Must FAIL.
    for prof in ("switch", "x360"):
        t = case_t(workdir, prof, "stop-during")
        zt = t + 1000
        remove_adapter_lines(workdir, prof,
                             lambda l, zt=zt: re.match(r"^%d rumble 0 0 raw" % zt, l) is not None)
        if prof == "switch":
            add_adapter_lines(workdir, prof,
                              ["%d rumble 0 0 raw %s" % (t + 5000, zero_report())])
        else:
            add_adapter_lines(workdir, prof,
                              ["%d rumble 0 0 raw " % (t + 5000)])


def scen_single_4000_start_delay(workdir):
    # single-4000: the first nonzero callback is delayed 3990 ms
    # (must fail the start delay check).
    for prof in ("switch", "x360"):
        t = case_t(workdir, prof, "single-4000")
        # remove the nonzero entries at t (first entry)
        remove_adapter_lines(workdir, prof,
                             lambda l, t=t: re.match(r"^%d rumble (?!0 0)\d+ \d+ raw" % t, l) is not None)
        # add a nonzero entry at t+3990
        if prof == "switch":
            _, _, el, er, exp_cb = EXPECTED["single-4000"]
            add_adapter_lines(workdir, prof,
                              ["%d rumble %d %d raw %s"
                               % (t + 3990, exp_cb[0], exp_cb[1],
                                  raw_report(el, er))])
        else:
            add_adapter_lines(workdir, prof,
                              ["%d rumble 30000 30000 raw " % (t + 3990)])


def scen_nonzero_after_zero(workdir):
    # amp-10: after the zero at t+500, a new nonzero at t+520
    # (still within the case's attribution window).
    for prof in ("switch", "x360"):
        t = case_t(workdir, prof, "amp-10")
        _, _, el, er, exp_cb = EXPECTED["amp-10"]
        if prof == "switch":
            add_adapter_lines(workdir, prof,
                              ["%d rumble %d %d raw %s"
                               % (t + 520, exp_cb[0], exp_cb[1],
                                  raw_report(el, er))])
        else:
            add_adapter_lines(workdir, prof,
                              ["%d rumble 6554 6554 raw " % (t + 520)])


def scen_case_spec_amplitude(workdir):
    # amp-10: the fixed case spec requires lo=hi=6554, but the
    # timeline is changed to lo=hi=7372 (a table value) in both
    # profiles.  The x360 adapter callback is changed together
    # (6554 -> 7372) so it stays consistent with the changed
    # requirement; only the fixed case spec check may FAIL.
    for prof in ("switch", "x360"):
        p = timeline_path(workdir, prof)
        out = []
        for l in read_lines(p):
            if re.match(r"CALL\s+amp-10\b", l):
                l = l.replace("lo=6554 hi=6554", "lo=7372 hi=7372")
            out.append(l)
        write_lines(p, out)
    # x360: amp-10's callback must follow the changed requirement.
    p = adapter_path(workdir, "x360")
    out = []
    for l in read_lines(p):
        if "rumble 6554 6554 raw" in l:
            l = l.replace("rumble 6554 6554 raw", "rumble 7372 7372 raw")
        out.append(l)
    write_lines(p, out)


def scen_case_spec_short_call(workdir):
    # single-4000: the fixed case spec requires its CALL to record
    # lo=30000 hi=30000; remove them (short CALL form).
    for prof in ("switch", "x360"):
        p = timeline_path(workdir, prof)
        out = []
        for l in read_lines(p):
            if re.match(r"CALL\s+single-4000\b", l):
                l = re.sub(r"CALL\s+single-4000\s+lo=\d+ hi=\d+ ", "CALL single-4000    ", l)
            out.append(l)
        write_lines(p, out)


def scen_missing_timeline_rc(workdir):
    for prof in ("switch", "x360"):
        p = os.path.join(workdir, prof, "timeline.rc")
        if os.path.exists(p):
            os.remove(p)


def apply_scenario(workdir, name):
    if name == "drop_x360_stop":
        scen_drop_x360_stop(workdir)
    elif name == "drop_switch_stop":
        scen_drop_switch_stop(workdir)
    elif name == "single_4000_ends_early":
        scen_single_4000_ends_early(workdir)
    elif name == "zero_mid_case":
        scen_zero_mid_case(workdir)
    elif name == "stop_during_zero_before_stop":
        scen_stop_during_zero_before_stop(workdir)
    elif name == "stop_during_zero_after_close":
        scen_stop_during_zero_after_close(workdir)
    elif name == "stop_during_zero_at_natural_end":
        scen_stop_during_zero_at_natural_end(workdir)
    elif name == "single_4000_start_delay":
        scen_single_4000_start_delay(workdir)
    elif name == "nonzero_after_zero":
        scen_nonzero_after_zero(workdir)
    elif name == "case_spec_amplitude":
        scen_case_spec_amplitude(workdir)
    elif name == "case_spec_short_call":
        scen_case_spec_short_call(workdir)
    elif name == "missing_timeline_rc":
        scen_missing_timeline_rc(workdir)
    else:
        raise RuntimeError("unknown scenario %s" % name)


def main():
    tmp = tempfile.mkdtemp(prefix="vinput-p11-selftest.")
    ok = True
    base = os.path.join(tmp, "base")
    os.makedirs(base)
    write_workdir(base)
    try:
        check_case_spec(base)
    except AssertionError as e:
        print("case spec check failed: %s" % e)
        ok = False
    if not check_base(base):
        ok = False

    for (mutation, reason) in MUTATION_EXPECT:
        d = os.path.join(tmp, mutation)
        shutil.copytree(base, d)
        M.MUTATORS[mutation](d)
        if not check_mutation(d, mutation, reason):
            ok = False

    # bad_device: switch pad name does not match.
    d = os.path.join(tmp, "bad_device")
    shutil.copytree(base, d)
    p = os.path.join(d, "switch", "timeline.out")
    lines = open(p).read().splitlines()
    lines[0] = "no gamepad"
    with open(p, "w") as f:
        f.write("\n".join(lines) + "\n")
    if not check_mutation(d, "bad_device", "missing PAD line"):
        ok = False

    # adapter_exit: adapter dies before amp-25.
    d = os.path.join(tmp, "adapter_exit")
    shutil.copytree(base, d)
    cutoff = None
    with open(os.path.join(base, "switch", "timeline.out")) as f:
        for line in f:
            if line.startswith("CALL amp-25"):
                cutoff = int(line.split("t=")[1].split()[0])
                break
    if cutoff is None:
        raise RuntimeError("amp-25 CALL not found")
    for profile in ("switch", "x360"):
        p = os.path.join(d, profile, "adapter.log")
        out = []
        for line in open(p):
            if "rumble" in line:
                ms = int(line.split()[0])
                if ms >= cutoff:
                    continue
            out.append(line)
        with open(p, "w") as f:
            f.writelines(out)
    if not check_mutation(d, "adapter_exit", "missing rumble callback for case amp-25"):
        ok = False

    for (name, reason) in EXTRA_SCENARIOS:
        d = os.path.join(tmp, name)
        shutil.copytree(base, d)
        apply_scenario(d, name)
        if not check_mutation(d, name, reason):
            ok = False

    if ok:
        print("p11_ff_upstream_validate_selftest: PASS")
    else:
        print("p11_ff_upstream_validate_selftest: FAIL")
    shutil.rmtree(tmp, ignore_errors=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
