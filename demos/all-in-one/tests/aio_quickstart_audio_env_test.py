#!/usr/bin/env python3
"""RED/GREEN: quickstart audio must run paplay with the AIO runtime env.

The quickstart verifier must set the container runtime env so paplay can reach
the PipeWire socket, and must record paplay's exit/stderr without printing
secrets.
"""
from __future__ import annotations

import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
HARNESS = ROOT / "tests" / "quickstart-verify.py"


def main() -> int:
    failures: list[str] = []
    if not HARNESS.is_file():
        failures.append(f"quickstart harness missing: {HARNESS}")
    else:
        text = HARNESS.read_text(encoding="utf-8")
        if "XDG_RUNTIME_DIR=/tmp/aio-runtime" not in text:
            failures.append("quickstart paplay does not set XDG_RUNTIME_DIR=/tmp/aio-runtime")
        if '"podman", "exec", "--env", "XDG_RUNTIME_DIR=/tmp/aio-runtime"' not in text:
            failures.append("quickstart paplay is not invoked with --env XDG_RUNTIME_DIR")
        if "paplay_rc" not in text or "paplay_stderr" not in text:
            failures.append("quickstart does not record paplay rc/stderr for diagnosis")
    if failures:
        print("RED_FAIL")
        for item in failures:
            print(" -", item)
        return 1
    print("QUICKSTART_AUDIO_ENV_OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())