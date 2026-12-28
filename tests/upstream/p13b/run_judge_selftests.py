#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Self-tests for judge_full_suite.py using synthetic GoogleTest logs."""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
JUDGE = os.path.join(HERE, "judge_full_suite.py")

CLEAN = """[==========] Running 3 tests from 1 test suite.
[ RUN      ] A.B
[       OK ] A.B (0 ms)
[==========] 3 tests from 1 test suite ran.
[  PASSED  ] 3 tests.
"""

ALLOWED = CLEAN.replace(
    "[  PASSED  ] 3 tests.",
    "[  PASSED  ] 2 tests.\n[  SKIPPED ] 1 test, listed below:\n"
    "[  SKIPPED ] EncoderVariants/EncoderTest.ValidateEncoder/vaapi\n"
    "[  SKIPPED ] 1 test, listed below:\n"
    "[  SKIPPED ] EncoderVariants/EncoderTest.ValidateEncoder/vaapi",
).replace(
    " 0 FAILED TESTS\n",
    " 0 FAILED TESTS\n"
    "[  FAILED  ] Configurations/AudioTest: SetUpTestSuite or TearDownTestSuite\n"
    " 1 FAILED TEST SUITES\n",
)
# The replace above duplicated the skip header; rebuild explicitly instead.
ALLOWED = """[==========] Running 3 tests from 2 test suites.
[  PASSED  ] 2 tests.
[  FAILED  ] 0 tests, listed below:
 0 FAILED TESTS
[  FAILED  ] Configurations/AudioTest: SetUpTestSuite or TearDownTestSuite
 1 FAILED TEST SUITES
[  SKIPPED ] 1 test, listed below:
[  SKIPPED ] Configurations/AudioTest.TestEncode/HIGH_STEREO
[==========] 3 tests from 2 test suites ran.
"""

INDIVIDUAL_FAIL = CLEAN.replace(
    "[  FAILED  ] 0 tests, listed below:\n 0 FAILED TESTS",
    "[  FAILED  ] 1 test, listed below:\n[  FAILED  ] A.B\n 1 FAILED TEST",
).replace("[  PASSED  ] 3 tests.", "[  PASSED  ] 2 tests.")

UNKNOWN_SUITE = ALLOWED.replace("Configurations/AudioTest", "Mystery/Suite")

TRUNCATED = "[==========] Running 3 tests from 1 test suite.\n[ RUN      ] A.B\n"

UNKNOWN_SKIP = CLEAN.replace(
    "[  PASSED  ] 3 tests.",
    "[  PASSED  ] 2 tests.",
).replace(
    "[  FAILED  ] 0 tests, listed below:",
    "[  SKIPPED ] 1 test, listed below:\n[  SKIPPED ] Mystery.Test\n"
    "[  FAILED  ] 0 tests, listed below:",
)

CASES = [
    # name, log, exit_code, min_tests, expected_verdict
    ("clean-pass", CLEAN, 0, 3, "PASS"),
    ("allowed-env-suite", ALLOWED, 1, 3, "PASS_WITH_ALLOWED_ENV_SUITE_FAILURES"),
    ("individual-fail", INDIVIDUAL_FAIL, 1, 3, "FAIL"),
    ("unknown-suite", UNKNOWN_SUITE, 1, 3, "FAIL"),
    ("truncated", TRUNCATED, 1, 3, "FAIL"),
    ("signal-exit", CLEAN, 139, 3, "FAIL"),
    ("timeout-exit", CLEAN, 124, 3, "FAIL"),
    ("unknown-skip", UNKNOWN_SKIP, 0, 3, "FAIL"),
    ("count-decrease", CLEAN, 0, 592, "FAIL"),
    ("rc-contradiction-clean-rc1", CLEAN, 1, 3, "FAIL"),
    ("rc-contradiction-allowed-rc0", ALLOWED, 0, 3, "FAIL"),
    ("empty-log", "", 1, 3, "FAIL"),
]


def main():
    failures = 0
    with tempfile.TemporaryDirectory() as td:
        for name, log, rc, minimum, expected in CASES:
            path = os.path.join(td, name + ".log")
            with open(path, "w", encoding="utf-8") as f:
                f.write(log)
            proc = subprocess.run(
                [sys.executable, JUDGE, path, str(rc), str(minimum)],
                capture_output=True, text=True,
            )
            verdict = None
            for line in proc.stdout.splitlines():
                if line.startswith("VERDICT="):
                    verdict = line.split("=", 1)[1]
            want_rc = 0 if expected.startswith("PASS") else 1
            ok = verdict == expected and proc.returncode == want_rc
            print(f"{'ok' if ok else 'FAIL'}: {name} verdict={verdict} rc={proc.returncode} (expected {expected})")
            if not ok:
                failures += 1
                print(proc.stdout)
                print(proc.stderr)
    if failures:
        print(f"{failures} judge self-test(s) failed")
        return 1
    print("judge self-tests ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
