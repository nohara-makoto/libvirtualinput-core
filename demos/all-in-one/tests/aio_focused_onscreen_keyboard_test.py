#!/usr/bin/env python3
"""Regression: focused keyboard uses the MWS on-screen keyboard with explicit
sidebar/toggle and real per-key clicks; the one-cycle observer is informational
and never treats an unclassified binary send as a keyboard PASS.

This test inspects harness source (no live browser) and fails closed if the
focused harness reverts to a hidden keyboard, a lowercase token for uppercase
on-screen keys, a swallowed click, or a send-based PASS.
"""
from __future__ import annotations

import pathlib
import sys

ROOT = pathlib.Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parents[1]
FOCUSED = ROOT / "tests" / "playwright" / "mws_input_focused_one_cycle_test.py"
STREAM = ROOT / "tests" / "playwright" / "stream.py"
OBSERVER = ROOT / "tests" / "playwright" / "mws_input_observer_init.js"
ONECYCLE = ROOT / "tests" / "playwright" / "mws_input_one_cycle_test.py"
KEYPROBE = ROOT / "tests" / "playwright" / "mws_input_key_probe.js"
KEYEVENT = ROOT / "tests" / "playwright" / "mws_input_key_event_probe.js"
QUICKSTART = ROOT / "tests" / "quickstart-verify.py"


def main() -> int:
    failures: list[str] = []
    if not FOCUSED.is_file():
        failures.append(f"focused harness missing: {FOCUSED}")
    else:
        f = FOCUSED.read_text(encoding="utf-8")
        if "stream._show_on_screen_keyboard(page)" not in f:
            failures.append("focused harness does not use the explicit show-keyboard helper")
        if "stream._click_key_real(page" not in f:
            failures.append("focused harness does not use real per-key mouse clicks")
        if "page.keyboard.type(token" in f or 'page.keyboard.press("Enter")' in f:
            failures.append("focused harness still uses physical keyboard.type/press")
        if 'token = "lvi" + os.urandom(3).hex()' not in f:
            failures.append("focused harness does not use the lowercase lvi+hex token")
        if "lookup = ch.upper() if ch.isalpha() else ch" not in f:
            failures.append("focused harness does not map source letters to uppercase on-screen keys")
        if "focus_video=False" not in f:
            failures.append("mouse phase does not hide the keyboard without a stray focus click")
        if "remote_resolution(args.main)" not in f:
            failures.append("focused harness does not record the remote resolution/coordinate scale")
        if "key_clicks" not in f:
            failures.append("focused harness does not record per-key click evidence")
        if "KEY_PROBE_JS" not in f or "key_dom_events" not in f or "dom_contract_ok" not in f:
            failures.append("focused harness does not record the real mousedown/up/click DOM contract")
        if "KEY_EVENT_PROBE_JS" not in f or "key_event_constructions" not in f:
            failures.append("focused harness does not record KeyboardEvent dispatch constructions")
    if not STREAM.is_file():
        failures.append(f"stream helper module missing: {STREAM}")
    else:
        s = STREAM.read_text(encoding="utf-8")
        if "class HarnessError" not in s:
            failures.append("stream helpers do not fail closed with HarnessError")
        if "def _show_on_screen_keyboard" not in s or "def _hide_on_screen_keyboard" not in s:
            failures.append("stream helpers do not separate show/hide keyboard operations")
        if "def _click_key_real" not in s:
            failures.append("stream helpers lack real per-key mouse click helper")
        if "def _enable_physical_keyboard" not in s:
            failures.append("stream helpers lack the distinct physical keyboard helper")
    if not OBSERVER.is_file():
        failures.append(f"transport observer missing: {OBSERVER}")
    else:
        o = OBSERVER.read_text(encoding="utf-8")
        if "keyPending" in o:
            failures.append("transport observer still uses key timing/keyPending")
        if "__vinputDomProbe" in o:
            failures.append("transport observer unexpectedly contains the DOM key probe")
        if "window.WebSocket = ObsWS" in o or "window.RTCDataChannel = ObsDC" in o:
            failures.append("transport observer replaces native constructors")
        if "kind: 'binary'" not in o and 'kind = \'binary\'' not in o:
            failures.append("transport observer does not classify binary frames safely")
    for probe, name in ((KEYPROBE, "key DOM contract probe"), (KEYEVENT, "KeyboardEvent dispatch probe")):
        if not probe.is_file():
            failures.append(f"{name} missing: {probe}")
    if not ONECYCLE.is_file():
        failures.append(f"one-cycle harness missing: {ONECYCLE}")
    else:
        o = ONECYCLE.read_text(encoding="utf-8")
        if "UNCLASSIFIED_SEND" not in o:
            failures.append("one-cycle does not report UNCLASSIFIED_SEND for binary sends")
        if 'verdict = "PASS"' in o and "keyboard_sends" not in o:
            failures.append("one-cycle has a PASS path not tied to keyboard classification")
        if "__vinputDomProbe" not in o:
            failures.append("one-cycle does not use the separate DOM key probe")
    if not QUICKSTART.is_file():
        failures.append(f"quickstart harness missing: {QUICKSTART}")
    elif "XDG_RUNTIME_DIR=/tmp/aio-runtime" not in QUICKSTART.read_text(encoding="utf-8"):
        failures.append("quickstart paplay lacks XDG_RUNTIME_DIR=/tmp/aio-runtime")
    if failures:
        print("RED_FAIL")
        for item in failures:
            print(" -", item)
        return 1
    print("FOCUSED_ONSCREEN_KEYBOARD_OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())