#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# P11 kernel differential comparator: RED-stage acceptance test (test only).
#
# Demonstrates that the CURRENT comparison logic (before the quality improvement)
# misses abnormal inputs, and that the NEW compare() interface must reject them.
#
# The test is self-contained: it builds synthetic capture/consumer logs and
# runs the comparator.  In RED it fails because compare() does not exist yet
# (interface missing); the legacy reference run also documents that abnormal
# inputs incorrectly PASS under the current sorted(set()) logic.
#
# Each abnormal case declares expected_fail_reasons; when the comparator
# is supposed to reject the case (expect=False) and does, the test verifies
# that at least one FAIL message matches an expected reason.
#
# Run: python3 tests/tools/ff_diff_compare_abnormal_test.py
# RED: exit non-zero.  GREEN: exit zero after compare() is implemented.

import importlib.util
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
COMPARATOR = os.path.join(ROOT, "tests", "tools", "ff_diff_compare.py")

# ---- Synthetic log helpers -------------------------------------------------

# 0x10 report layout: [0]=0x10 [1]=packet_num [2..5]=left frame [6..9]=right
# frame: [o+1]=hi_code, [o+2]=flags, [o+3]=lo_code (0x40 base + idx*2).
# AMPS[78]=40809 -> hi_code=0x9c, lo_code=0x67 (lo_idx=78, flags bit7=0).
# AMPS[10]=3100  -> hi_code=0x14, lo_code=0x45 (lo_idx=10).
ZERO_REP = bytes.fromhex("10 00 00 00 00 00 00 00 00 00")                 # all zero
LOW_REP  = bytes.fromhex("10 00 00 9c 00 67 00 00 00 00")                 # left=40809, right=0
LOW_3100 = bytes.fromhex("10 00 00 14 00 45 00 00 00 00")                 # left=3100,  right=0
HIGH_REP = bytes.fromhex("10 00 00 00 00 00 00 9c 00 67")                 # left=0,     right=40809


def rumble(raw, ts):
    return "RUMBLE " + " ".join("%02x" % b for b in raw) + " %d\n" % ts


def upload(eid, strong, weak, length, delay, ts):
    return "UPLOAD %d %d %d %d %d %d\n" % (eid, strong, weak, length, delay, ts)


def play(eid, count, ts):
    return "PLAY %d %d %d\n" % (eid, count, ts)


def stop(eid, ts):
    return "STOP_BEGIN %d %d\n" % (eid, ts)


def rmff(eid, ts):
    return "RMFF_BEGIN %d %d\n" % (eid, ts)


def close_fd(ts):
    return "CLOSE %d\n" % ts


def mode_line(mode, ts):
    return "MODE %s %d\n" % (mode, ts)


def write_log(path, lines):
    with open(path, "w") as f:
        f.writelines(lines)


# ---- Legacy reference: replicates CURRENT (buggy) comparator logic ---------

AMPS = [0, 514, 775, 921, 1096, 1303, 1550, 1843, 2192, 2606, 3100, 3686, 4383,
        5213, 6199, 7372, 7698, 8039, 8395, 8767, 9155, 9560, 9984, 10426, 10887,
        11369, 11873, 12398, 12947, 13520, 14119, 14744, 15067, 15397, 15734,
        16079, 16431, 16790, 17158, 17534, 17918, 18310, 18711, 19121, 19540,
        19967, 20405, 20851, 21308, 21775, 22251, 22739, 23236, 23745, 24265,
        24797, 25340, 25894, 26462, 27041, 27633, 28238, 28856, 29488, 30134,
        30794, 31468, 32157, 32861, 33581, 34316, 35068, 35836, 36620, 37422,
        38242, 39079, 39935, 40809, 41703, 42616, 43549, 44503, 45477, 46473,
        47491, 48531, 49593, 50679, 51789, 52923, 54082, 55266, 56476, 57713,
        58977, 60268, 61588, 62936, 64315, 65535]
LEGACY_ZERO = ((0, 0), (0, 0))


def legacy_decoded(raw):
    if len(raw) < 10:
        return LEGACY_ZERO
    def df(off):
        hi_code = raw[off + 1] & 0xFE
        hi_idx = hi_code // 2
        lo_val = raw[off + 3]
        if hi_idx >= len(AMPS) or lo_val < 0x40 or lo_val > 0x72:
            return None
        lo_idx = (lo_val - 0x40) * 2 + (1 if (raw[off + 2] & 0x80) else 0)
        if lo_idx >= len(AMPS):
            return None
        return (AMPS[lo_idx], AMPS[hi_idx])
    left = df(2)
    right = df(6)
    if left is None or right is None:
        return LEGACY_ZERO  # BUG: invalid treated as zero
    return (left, right)


def legacy_compare(real_cap, vinput_cap):
    def parse(path):
        rows = []
        with open(path) as f:
            for line in f:
                p = line.split()
                if p and p[0] == "RUMBLE":
                    rows.append(bytes(int(x, 16) for x in p[1:-1]))
        return rows

    real = sorted(set(legacy_decoded(r) for r in parse(real_cap)))
    vinput = sorted(set(legacy_decoded(r) for r in parse(vinput_cap)))
    return real == vinput


# ---- Cases -----------------------------------------------------------------

# Normal natural: left -> stop -> right -> stop.  Both paths identical.
NORMAL_CAP_NAT = [
    rumble(ZERO_REP, 1000),          # kernel init report (before test start)
    rumble(LOW_REP, 2000),           # low-only play
    rumble(LOW_REP, 2100),           # periodic retransmission (consecutive dup)
    rumble(ZERO_REP, 2200),          # natural expiration / stop (200 ms)
    rumble(HIGH_REP, 4000),          # high-only play
    rumble(HIGH_REP, 4100),          # periodic retransmission (consecutive dup)
    rumble(ZERO_REP, 4200),          # stop (200 ms)
]
NORMAL_CONS_NAT = [
    mode_line("natural", 1500),
    upload(0, 40000, 0, 200, 0, 1500),
    play(0, 1, 2000),
    # natural mode: no STOP
    upload(0, 0, 40000, 200, 0, 3500),
    play(0, 1, 4000),
    close_fd(5000),
]

# Normal explicit: left(5000ms) stop at 300ms -> stop -> right(5000ms) stop at 300ms
NORMAL_CAP_EXP = [
    rumble(ZERO_REP, 1000),
    rumble(LOW_REP, 2000),           # low-only play
    rumble(LOW_REP, 2100),
    rumble(ZERO_REP, 2250),          # explicit stop at 2250 (250ms after play)
    rumble(HIGH_REP, 4000),          # high-only play
    rumble(HIGH_REP, 4100),
    rumble(ZERO_REP, 4250),          # explicit stop at 4250 (50ms before RMFF)
]
NORMAL_CONS_EXP = [
    mode_line("explicit", 1500),
    upload(0, 40000, 0, 5000, 0, 1500),
    play(0, 1, 2000),
    stop(0, 2200),
    rmff(0, 2300),
    upload(0, 0, 40000, 5000, 0, 3500),
    play(0, 1, 4000),
    stop(0, 4200),
    rmff(0, 4300),
    close_fd(4500),
]


CASES = [
    {
        "name": "normal_natural_both_paths_match",
        "expect": True,
        "real_cap": NORMAL_CAP_NAT, "vinput_cap": list(NORMAL_CAP_NAT),
        "real_cons": NORMAL_CONS_NAT, "vinput_cons": NORMAL_CONS_NAT,
    },
    {
        "name": "normal_explicit_both_paths_match",
        "expect": True,
        "real_cap": NORMAL_CAP_EXP, "vinput_cap": list(NORMAL_CAP_EXP),
        "real_cons": NORMAL_CONS_EXP, "vinput_cons": NORMAL_CONS_EXP,
    },
    {
        "name": "periodic_retransmission_collapsed",
        "expect": True,
        "real_cap": [rumble(ZERO_REP, 1000), rumble(LOW_REP, 2000),
                     rumble(LOW_REP, 2100), rumble(LOW_REP, 2200),
                     rumble(ZERO_REP, 2300), rumble(HIGH_REP, 4000),
                     rumble(HIGH_REP, 4100), rumble(ZERO_REP, 4300)],
        "vinput_cap": list(NORMAL_CAP_NAT),
        "real_cons": NORMAL_CONS_NAT, "vinput_cons": NORMAL_CONS_NAT,
    },
    # ---- Abnormal: comparator must NOT pass these ----
    {
        "name": "different_start_times_between_paths",
        "expect": False,
        "real_cap": list(NORMAL_CAP_NAT),
        "vinput_cap": list(NORMAL_CAP_NAT),
        "real_cons": NORMAL_CONS_NAT,
        "vinput_cons": [mode_line("natural", 9000),   # start 5s later than real
                        upload(0, 40000, 0, 200, 0, 9000),
                        play(0, 1, 9000),
                        upload(0, 0, 40000, 200, 0, 10500),
                        play(0, 1, 10500)],
        "expected_fail_reasons": ["non-zero report before test start"],
    },
    {
        "name": "nonzero_before_virtual_test_start",
        "expect": False,
        "real_cap": list(NORMAL_CAP_NAT),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2500),   # non-zero BEFORE vinput test start (4000)
                       rumble(LOW_REP, 4000),   # vinput test start
                       rumble(ZERO_REP, 4200),
                       rumble(HIGH_REP, 6000),
                       rumble(ZERO_REP, 6200)],
        "real_cons": NORMAL_CONS_NAT,
        "vinput_cons": [mode_line("natural", 1500),
                        upload(0, 40000, 0, 200, 0, 1500),
                        play(0, 1, 4000),   # test start at 4000
                        upload(0, 0, 40000, 200, 0, 5500),
                        play(0, 1, 6000)],
        "expected_fail_reasons": ["non-zero report before test start"],
    },
    {
        "name": "natural_vibration_continues_past_expiration",
        "expect": False,
        "real_cap": list(NORMAL_CAP_NAT),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(LOW_REP, 2100),
                       # NO zero at 2200 - vibration continues past 200ms length
                       rumble(LOW_REP, 3000),
                       rumble(ZERO_REP, 3200),
                       rumble(HIGH_REP, 4000),
                       rumble(ZERO_REP, 4200)],
        "real_cons": NORMAL_CONS_NAT,
        "vinput_cons": NORMAL_CONS_NAT,
        "expected_fail_reasons": ["natural duration"],
    },
    {
        "name": "right_side_timing_abnormality",
        "expect": False,
        "real_cap": list(NORMAL_CAP_NAT),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(ZERO_REP, 2200),
                       rumble(HIGH_REP, 4000),
                       rumble(ZERO_REP, 4100),   # high stops after only 100ms (too short)
                       rumble(HIGH_REP, 4500),   # restarts
                       rumble(ZERO_REP, 4700)],
        "real_cons": NORMAL_CONS_NAT,
        "vinput_cons": NORMAL_CONS_NAT,
        "expected_fail_reasons": ["non-zero phase order mismatch"],
    },
    {
        "name": "vibration_after_explicit_stop",
        "expect": False,
        "real_cap": list(NORMAL_CAP_EXP),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(ZERO_REP, 2300),   # explicit stop at 2300
                       rumble(LOW_REP, 2400),    # vibration RESTARTS after stop!
                       rumble(ZERO_REP, 2600),
                       rumble(HIGH_REP, 4000),
                       rumble(ZERO_REP, 4300)],
        "real_cons": NORMAL_CONS_EXP,
        "vinput_cons": NORMAL_CONS_EXP,
        "expected_fail_reasons": ["STOP did not cause stop"],
    },
    {
        "name": "invalid_report_treated_as_zero",
        "expect": False,
        "real_cap": list(NORMAL_CAP_NAT),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(bytes.fromhex("10 00 00 01 00 01 00 01 00 01"), 2200),
                       # invalid report at where zero should be - treated as zero by legacy
                       rumble(HIGH_REP, 4000),
                       rumble(ZERO_REP, 4200)],
        "real_cons": NORMAL_CONS_NAT,
        "vinput_cons": NORMAL_CONS_NAT,
        "expected_fail_reasons": ["invalid HID report"],
    },
    # ---- Stop cause separation: new abnormal tests ----
    {
        "name": "natural_ended_by_close_not_expiration",
        "expect": False,
        "real_cap": list(NORMAL_CAP_NAT),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(LOW_REP, 2100),
                       # vibration continues past 200ms natural expiration (no zero at 2200)
                       rumble(LOW_REP, 3000),
                       # stops at close time (3000), not at natural expiration (2200)
                       rumble(ZERO_REP, 3000),
                       rumble(HIGH_REP, 4000),
                       rumble(ZERO_REP, 4200)],
        "real_cons": NORMAL_CONS_NAT,
        "vinput_cons": [mode_line("natural", 1500),
                        upload(0, 40000, 0, 200, 0, 1500),
                        play(0, 1, 2000),
                        # natural mode: no STOP
                        close_fd(3000),  # fd closed at 3000, vibration stops due to close
                        upload(0, 0, 40000, 200, 0, 3500),
                        play(0, 1, 4000),
                        close_fd(5000)],
        "expected_fail_reasons": ["natural duration"],
    },
    {
        "name": "explicit_stop_ignored_rmff_stops",
        "expect": False,
        "real_cap": list(NORMAL_CAP_EXP),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(LOW_REP, 2100),
                       # STOP issued at 2300 but vibration continues (stop ignored)
                       rumble(LOW_REP, 2400),
                       rumble(LOW_REP, 2500),
                       # stops at RMFF time (2600), not at STOP time (2300)
                       rumble(ZERO_REP, 2600),
                       rumble(HIGH_REP, 4000),
                       rumble(ZERO_REP, 4300)],
        "real_cons": NORMAL_CONS_EXP,
        "vinput_cons": [mode_line("explicit", 1500),
                        upload(0, 40000, 0, 5000, 0, 1500),
                        play(0, 1, 2000),
                        stop(0, 2300),   # explicit stop at 2300 (ignored)
                        # RMFF at 2600 - vibration stops here, not at STOP
                        rmff(0, 2600),
                        upload(0, 0, 40000, 5000, 0, 3500),
                        play(0, 1, 4000),
                        stop(0, 4300),
                        rmff(0, 4300)],
        "expected_fail_reasons": ["STOP did not cause stop"],
    },
    {
        "name": "explicit_ends_early_before_stop",
        "expect": False,
        "real_cap": list(NORMAL_CAP_EXP),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(LOW_REP, 2100),
                       # vibration ends at 2200, well before explicit STOP at 2300
                       rumble(ZERO_REP, 2200),
                       rumble(ZERO_REP, 2300),  # STOP at 2300 but already zero
                       rumble(HIGH_REP, 4000),
                       rumble(ZERO_REP, 4300)],
        "real_cons": NORMAL_CONS_EXP,
        "vinput_cons": [mode_line("explicit", 1500),
                        upload(0, 40000, 0, 5000, 0, 1500),
                        play(0, 1, 2000),
                        stop(0, 2300),
                        rmff(0, 2300),
                        upload(0, 0, 40000, 5000, 0, 3500),
                        play(0, 1, 4000),
                        stop(0, 4300),
                        rmff(0, 4300)],
        "expected_fail_reasons": ["already zero before STOP"],
    },
    {
        "name": "right_only_abnormal_duration",
        "expect": False,
        "real_cap": list(NORMAL_CAP_NAT),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(ZERO_REP, 2200),
                       rumble(HIGH_REP, 4000),
                       # right side runs for 2000ms instead of 200ms
                       rumble(HIGH_REP, 5000),
                       rumble(HIGH_REP, 5100),
                       rumble(ZERO_REP, 6000)],
        "real_cons": NORMAL_CONS_NAT,
        "vinput_cons": NORMAL_CONS_NAT,
        "expected_fail_reasons": ["natural duration"],
    },
    # ---- STOP/RMFF causality: new abnormal tests ----
    {
        "name": "rmff_before_zero_report",
        "expect": False,
        "real_cap": list(NORMAL_CAP_EXP),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(LOW_REP, 2100),
                       # zero at 2400 coincides with RMFF_BEGIN (2400),
                       # so STOP_BEGIN (2300) <= 2400 < RMFF_BEGIN (2400) is FALSE.
                       rumble(ZERO_REP, 2400),
                       rumble(HIGH_REP, 4000),
                       rumble(ZERO_REP, 4250)],
        "real_cons": NORMAL_CONS_EXP,
        "vinput_cons": [mode_line("explicit", 1500),
                        upload(0, 40000, 0, 5000, 0, 1500),
                        play(0, 1, 2000),
                        stop(0, 2300),
                        # RMFF_BEGIN=2400 coincides with zero report - causal link broken.
                        # With BEGIN timestamps: 2300 <= 2400 < 2400 → FALSE → correct FAIL.
                        rmff(0, 2400),
                        upload(0, 0, 40000, 5000, 0, 3500),
                        play(0, 1, 4000),
                        stop(0, 4200),
                        rmff(0, 4300),
                        close_fd(4500)],
        "expected_fail_reasons": ["STOP did not cause stop"],
    },
    {
        "name": "missing_stop_log",
        "expect": False,
        "real_cap": list(NORMAL_CAP_EXP),
        "vinput_cap": list(NORMAL_CAP_EXP),
        "real_cons": NORMAL_CONS_EXP,
        # vinput_cons: NORMAL_CONS_EXP with only the first STOP line removed.
        "vinput_cons": [l for l in NORMAL_CONS_EXP if l != stop(0, 2200)],
        "expected_fail_reasons": ["STOP log missing"],
    },
    {
        "name": "missing_rmff_log",
        "expect": False,
        "real_cap": list(NORMAL_CAP_EXP),
        "vinput_cap": list(NORMAL_CAP_EXP),
        "real_cons": NORMAL_CONS_EXP,
        # vinput_cons: NORMAL_CONS_EXP with only the first RMFF line removed.
        "vinput_cons": [l for l in NORMAL_CONS_EXP if l != rmff(0, 2300)],
        "expected_fail_reasons": ["RMFF log missing"],
    },
    {
        "name": "missing_close_log",
        "expect": False,
        "real_cap": list(NORMAL_CAP_EXP),
        "vinput_cap": list(NORMAL_CAP_EXP),
        "real_cons": NORMAL_CONS_EXP,
        # vinput_cons: NORMAL_CONS_EXP with only the CLOSE line removed.
        "vinput_cons": [l for l in NORMAL_CONS_EXP if l != close_fd(4500)],
        "expected_fail_reasons": ["CLOSE log missing"],
    },
    {
        "name": "natural_ended_by_next_effect_not_expiration",
        "expect": False,
        "real_cap": list(NORMAL_CAP_NAT),
        "vinput_cap": [rumble(ZERO_REP, 1000),
                       rumble(LOW_REP, 2000),
                       rumble(LOW_REP, 2100),
                       # NO zero at 2200 - vibration continues past 200ms length
                       # stops at next effect's upload time (3500), not at expiration
                       rumble(LOW_REP, 3000),
                       rumble(ZERO_REP, 3500),
                       rumble(HIGH_REP, 4000),
                       rumble(ZERO_REP, 4200)],
        "real_cons": NORMAL_CONS_NAT,
        "vinput_cons": [mode_line("natural", 1500),
                        upload(0, 40000, 0, 200, 0, 1500),
                        play(0, 1, 2000),
                        # natural mode: no STOP
                        # next effect upload at 3500 causes stop (not expiration)
                        upload(0, 0, 40000, 200, 0, 3500),
                        play(0, 1, 4000),
                        close_fd(5000)],
        "expected_fail_reasons": ["next effect operation"],
    },
]

# missing_stop_log / missing_rmff_log / missing_close_log must derive from
# the normal logs by removing only the intended log line.
EXPECTED_MISSING_DROPS = {
    "missing_stop_log": stop(0, 2200),
    "missing_rmff_log": rmff(0, 2300),
    "missing_close_log": close_fd(4500),
}


def verify_missing_log_cases():
    for name, drop in EXPECTED_MISSING_DROPS.items():
        case = next(c for c in CASES if c["name"] == name)
        assert case["real_cap"] == list(NORMAL_CAP_EXP), name
        assert case["vinput_cap"] == list(NORMAL_CAP_EXP), name
        assert case["real_cons"] == NORMAL_CONS_EXP, name
        expected_vcons = [l for l in NORMAL_CONS_EXP if l != drop]
        assert case["vinput_cons"] == expected_vcons, name


verify_missing_log_cases()


def main():
    # Try to import the new interface (does not exist in RED).
    compare = None
    spec = importlib.util.spec_from_file_location("ff_diff_compare", COMPARATOR)
    if spec and spec.loader:
        mod = importlib.util.module_from_spec(spec)
        try:
            spec.loader.exec_module(mod)
            compare = getattr(mod, "compare", None)
        except Exception as exc:  # noqa: BLE001
            print("RED: could not load comparator module: %s" % exc)

    all_ok = True
    for case in CASES:
        with tempfile.TemporaryDirectory() as td:
            rcap = os.path.join(td, "real.cap"); vcap = os.path.join(td, "v.cap")
            rcons = os.path.join(td, "real.cons"); vcons = os.path.join(td, "v.cons")
            write_log(rcap, case["real_cap"]); write_log(vcap, case["vinput_cap"])
            write_log(rcons, case["real_cons"]); write_log(vcons, case["vinput_cons"])

            # Legacy reference (current behaviour): documents the bug.
            legacy_ok = legacy_compare(rcap, vcap)
            legacy_bug = (legacy_ok == case["expect"])

            if compare is None:
                print("RED: %s: compare() not implemented (interface missing)"
                      % case["name"])
                print("   legacy(current) result=%s expect=%s %s"
                      % (legacy_ok, case["expect"],
                         "BUG: current logic misses this" if legacy_ok else ""))
                all_ok = False
                continue

            passed, msgs = compare(rcap, vcap, rcons, vcons)
            ok = (passed == case["expect"])
            if ok and not passed and not case["expect"]:
                # This abnormal case is supposed to FAIL.  The comparator
                # must reject it, and the failure reason must match the
                # expected reason for the intended abnormality.
                expected = case.get("expected_fail_reasons", [])
                if expected:
                    reason_ok = any(r in m for m in msgs for r in expected)
                    if not reason_ok:
                        print("   UNEXPECTED FAIL REASONS:")
                        for m in msgs:
                            print("   %s" % m)
                        ok = False
            print("%s: %s compare=%s expect=%s legacy=%s"
                  % ("PASS" if ok else "FAIL", case["name"], passed, case["expect"], legacy_ok))
            if not ok:
                all_ok = False
                for m in msgs:
                    print("   %s" % m)

    if compare is None:
        print("RESULT: RED - compare() interface not implemented yet")
        return 1
    print("RESULT: %s" % ("PASS" if all_ok else "FAIL"))
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
