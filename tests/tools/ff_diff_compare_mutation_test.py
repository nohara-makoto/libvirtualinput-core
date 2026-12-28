#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# Mutation test for the strict STOP/RMFF causality check.
#
# The comparator must enforce, with no tolerance:
#     STOP_BEGIN <= first_zero_after_stop < RMFF_BEGIN
# This script proves the check is essential: it creates a mutated copy of
# ff_diff_compare.py with the strict causality condition disabled, then
# runs the rmff_before_zero_report case from
# ff_diff_compare_abnormal_test.py against both the real comparator and
# the mutated copy.  Expected evidence:
#   - real comparator: FAIL, with "STOP did not cause stop"
#   - mutated comparator: PASS (incorrect - the mutation removes the
#     only check that rejects the case)
#
# Run: python3 tests/tools/ff_diff_compare_mutation_test.py
# Exit 0 on success.

import importlib.util
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
COMPARATOR = os.path.join(HERE, "ff_diff_compare.py")
ABNORMAL_TEST = os.path.join(HERE, "ff_diff_compare_abnormal_test.py")

COND_REAL = "stop_begin_ts <= first_zero_after_stop < rmff_begin_ts,"
COND_VINPUT = "vstop_begin_ts <= first_zero_after_stop_v < vrmff_begin_ts,"


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main():
    src = open(COMPARATOR).read()
    if COND_REAL not in src or COND_VINPUT not in src:
        print("MUTATION TEST: strict causality check not found in comparator source")
        return 1

    mutated_src = src.replace(COND_REAL, "True,").replace(COND_VINPUT, "True,")

    with tempfile.TemporaryDirectory() as td:
        mut_path = os.path.join(td, "ff_diff_compare_mutated.py")
        with open(mut_path, "w") as f:
            f.write(mutated_src)
        mut_mod = load_module("ff_diff_compare_mutated", mut_path)

        t = load_module("ff_diff_compare_abnormal_test", ABNORMAL_TEST)
        case = None
        for c in t.CASES:
            if c["name"] == "rmff_before_zero_report":
                case = c
                break
        if case is None:
            print("MUTATION TEST: rmff_before_zero_report case not found")
            return 1

        rcap = os.path.join(td, "real.cap")
        vcap = os.path.join(td, "vinput.cap")
        rcons = os.path.join(td, "real.cons")
        vcons = os.path.join(td, "vinput.cons")
        t.write_log(rcap, case["real_cap"])
        t.write_log(vcap, case["vinput_cap"])
        t.write_log(rcons, case["real_cons"])
        t.write_log(vcons, case["vinput_cons"])

        real_mod = load_module("ff_diff_compare_real", COMPARATOR)

        passed, msgs = real_mod.compare(rcap, vcap, rcons, vcons)
        print("real comparator on rmff_before_zero_report: passed=%s" % passed)
        for m in msgs:
            print("  FAIL: %s" % m.replace("\n", "\n  FAIL: "))
        if passed:
            print("MUTATION TEST: FAIL - real comparator incorrectly passes "
                  "rmff_before_zero_report")
            return 1
        if not any("STOP did not cause stop" in m for m in msgs):
            print("MUTATION TEST: FAIL - expected reason 'STOP did not cause stop' "
                  "not found")
            return 1

        passed_mut, msgs_mut = mut_mod.compare(rcap, vcap, rcons, vcons)
        print("mutated comparator on rmff_before_zero_report: passed=%s" % passed_mut)
        if not passed_mut:
            print("MUTATION TEST: FAIL - mutated comparator still rejects the case")
            for m in msgs_mut:
                print("  FAIL: %s" % m.replace("\n", "\n  FAIL: "))
            return 1

    print("MUTATION TEST: PASS (strict causality check is essential; "
          "rmff_before_zero_report incorrectly passes without it)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
