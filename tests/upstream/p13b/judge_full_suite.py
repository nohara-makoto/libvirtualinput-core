#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Strict judge for the Sunshine full test_sunshine run.

Reads a GoogleTest text log plus the process exit code and decides:

  PASS                               - clean run, exit code 0
  PASS_WITH_ALLOWED_ENV_SUITE_FAILURES
                                     - only allow-listed env-dependent
                                       suite-setup failures, exit code 1
  FAIL                               - anything else (individual test
                                       failures, unknown suite failures,
                                       unknown skips, truncated log,
                                       abnormal/signal/timeout exit,
                                       count decrease, exit-code mismatch)

Usage: judge_full_suite.py LOG EXIT_CODE [MIN_TESTS]
Exit status: 0 for PASS / PASS_WITH_ALLOWED_ENV_SUITE_FAILURES, 1 for FAIL.
A machine-readable summary is printed as KEY=VALUE lines.
"""
import re
import sys

ALLOWED_SUITE_FAILURES = {
    "Configurations/AudioTest",
    "MouseInputs/MouseHIDTest",
    "EncoderVariants/EncoderTest",
}

ALLOWED_SKIPS = {
    "UtfUtilsTest.UtfUtilsNotAvailableOnNonWindows",
    "SystemTrayDisabled.ReportsDisabledBuild",
    "Configurations/AudioTest.TestEncode/HIGH_STEREO",
    "Configurations/AudioTest.TestEncode/SURROUND51",
    "Configurations/AudioTest.TestEncode/SURROUND71",
    "Configurations/AudioTest.TestEncode/SURROUND51_CUSTOM",
    "MouseInputs/MouseHIDTest.MoveInputTest/0",
    "MouseInputs/MouseHIDTest.MoveInputTest/1",
    "MouseInputs/MouseHIDTest.AbsMoveInputTest/0",
    "MouseInputs/MouseHIDTest.AbsMoveInputTest/1",
    "EncoderVariants/EncoderTest.ValidateEncoder/nvenc",
    "EncoderVariants/EncoderTest.ValidateEncoder/vaapi",
    "EncoderVariants/EncoderTest.ValidateEncoder/software",
}

DEFAULT_MIN_TESTS = 592


def main():
    if len(sys.argv) < 3:
        print("usage: judge_full_suite.py LOG EXIT_CODE [MIN_TESTS]", file=sys.stderr)
        return 2
    log_path = sys.argv[1]
    try:
        exit_code = int(sys.argv[2])
    except ValueError:
        print("VERDICT=FAIL")
        print("REASON=unparseable-exit-code")
        return 1
    min_tests = DEFAULT_MIN_TESTS
    if len(sys.argv) > 3:
        try:
            min_tests = int(sys.argv[3])
        except ValueError:
            print("VERDICT=FAIL")
            print("REASON=unparseable-min-tests")
            return 1

    reasons = []

    try:
        with open(log_path, "r", encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError as e:
        print("VERDICT=FAIL")
        print(f"REASON=log-unreadable:{e}")
        return 1
    if not text.strip():
        print("VERDICT=FAIL")
        print("REASON=log-empty")
        return 1

    # --- counts ---------------------------------------------------------
    ran_m = None
    for m in re.finditer(r"\[==========\] (\d+) tests? from (\d+) test suites? ran\.", text):
        ran_m = m
    if ran_m is None:
        reasons.append("log-truncated-no-final-ran-line")
        ran = suites = -1
    else:
        ran = int(ran_m.group(1))
        suites = int(ran_m.group(2))
        if ran < min_tests:
            reasons.append(f"test-count-decreased:{ran}<{min_tests}")

    passed = -1
    for m in re.finditer(r"\[  PASSED  \] (\d+) tests\.", text):
        passed = int(m.group(1))

    # GoogleTest omits the "[  FAILED  ] N tests, listed below:" block
    # entirely on a clean run (verified against real test_sunshine logs).
    # Absence therefore means zero individual failures -- unless summary
    # listing lines for individual failed tests are present anyway.
    failed_count = 0
    m = list(re.finditer(r"\[  FAILED  \] (\d+) tests?, listed below:", text))
    if m:
        failed_count = int(m[-1].group(1))
    individual_listed = []
    for mm in re.finditer(r"^\[  FAILED  \] ([^\s:][^\n]*?)\s*$", text, re.MULTILINE):
        entry = mm.group(1).strip()
        if entry.endswith("SetUpTestSuite or TearDownTestSuite"):
            continue
        if re.fullmatch(r"\d+ tests?(, listed below:)?", entry) or entry.endswith("listed below:"):
            continue
        if re.fullmatch(r"\d+ FAILED TESTS?", entry):
            continue
        individual_listed.append(entry)
    if individual_listed and failed_count == 0:
        failed_count = len([e for e in individual_listed if not e.endswith("(0 ms)")])
        if failed_count == 0:
            failed_count = len(individual_listed)
    if failed_count != 0:
        reasons.append(f"individual-test-failures:{failed_count}")
    if passed == -1:
        reasons.append("no-passed-line")

    # Suite-level (SetUpTestSuite/TearDownTestSuite) failures, unique.
    suite_failures = set()
    for mm in re.finditer(
        r"^\[  FAILED  \] (.+): SetUpTestSuite or TearDownTestSuite\s*$",
        text,
        re.MULTILINE,
    ):
        suite_failures.add(mm.group(1).strip())
    sm = list(re.finditer(r"(\d+) FAILED TEST SUITES", text))
    if suite_failures:
        if not sm:
            reasons.append("suite-failures-without-count-line")
        elif int(sm[-1].group(1)) != len(suite_failures):
            reasons.append("suite-failure-count-mismatch")
    elif sm and int(sm[-1].group(1)) != 0:
        reasons.append("suite-failure-count-without-entries")
    unknown_suites = suite_failures - ALLOWED_SUITE_FAILURES
    if unknown_suites:
        reasons.append("unknown-suite-failures:" + ",".join(sorted(unknown_suites)))

    # Skipped tests (only the summary listing, without "(0 ms)" suffixes).
    skipped = []
    skip_header = list(re.finditer(r"\[  SKIPPED \] (\d+) tests?, listed below:", text))
    if skip_header:
        declared = int(skip_header[-1].group(1))
        tail = text[skip_header[-1].end():]
        for mm in re.finditer(r"^\[  SKIPPED \] ([^\s(]+)\s*$", tail, re.MULTILINE):
            skipped.append(mm.group(1))
        if len(skipped) != declared:
            reasons.append(f"skip-count-mismatch:{len(skipped)}!={declared}")
    unknown_skips = [s for s in skipped if s not in ALLOWED_SKIPS]
    if unknown_skips:
        reasons.append("unknown-skips:" + ",".join(sorted(unknown_skips)))

    # Accounting: passed + skipped + individually failed == ran.
    if ran >= 0 and passed >= 0 and failed_count >= 0:
        if passed + len(skipped) + failed_count != ran:
            reasons.append(
                f"count-accounting-mismatch:passed={passed}+skipped={len(skipped)}"
                f"+failed={failed_count}!=ran={ran}"
            )

    # --- exit code consistency -----------------------------------------
    failure_free = not reasons and not suite_failures
    if exit_code == 124:
        reasons.append("timeout-exit-124")
    elif exit_code >= 128 or exit_code < 0:
        reasons.append(f"abnormal-exit:{exit_code}")
    elif exit_code == 0:
        if suite_failures:
            reasons.append("exit-code-contradiction:rc0-with-suite-failures")
    elif exit_code == 1:
        if failure_free:
            reasons.append("exit-code-contradiction:rc1-without-failures")
    else:
        reasons.append(f"unexpected-exit-code:{exit_code}")

    print(f"ran={ran}")
    print(f"suites={suites}")
    print(f"passed={passed}")
    print(f"failed_individual={failed_count}")
    print(f"skipped={len(skipped)}")
    print("suite_failures=" + (",".join(sorted(suite_failures)) if suite_failures else "-"))
    print(f"exit_code={exit_code}")

    if reasons:
        print("VERDICT=FAIL")
        for r in reasons:
            print(f"REASON={r}")
        return 1
    if suite_failures:
        print("VERDICT=PASS_WITH_ALLOWED_ENV_SUITE_FAILURES")
        return 0
    print("VERDICT=PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
